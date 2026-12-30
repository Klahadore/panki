import PankiCore
import SwiftUI

/// Renders a card's markdown, including LaTeX.
struct MarkdownView: View {
    let text: String
    var fontSize: CGFloat = 15

    var body: some View {
        let blocks = Markdown.parse(text)
        // Short prose reads best centred, like a paper flashcard; anything structured is left-aligned.
        let centred = blocks.allSatisfy(\.isCentrable)
        VStack(alignment: centred ? .center : .leading, spacing: fontSize * 0.75) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block, fontSize: fontSize)
            }
        }
        .multilineTextAlignment(centred ? .center : .leading)
        .frame(maxWidth: .infinity, alignment: centred ? .center : .leading)
        .textSelection(.enabled)
    }
}

private extension MarkdownBlock {
    var isCentrable: Bool {
        switch self {
        case .heading, .paragraph, .math, .image: true
        default: false
        }
    }
}

private struct BlockView: View {
    let block: MarkdownBlock
    let fontSize: CGFloat

    var body: some View {
        switch block {
        case .heading(let level, let content):
            InlineText(content: content, fontSize: fontSize * headingScale(level))
                .fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let content):
            InlineText(content: content, fontSize: fontSize)
        case .code(_, let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(verbatim: code)
                    .font(.system(size: fontSize * 0.87, design: .monospaced))
                    .padding(fontSize * 0.7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .multilineTextAlignment(.leading)
        case .math(let latex):
            MathBlockView(latex: latex, fontSize: fontSize * 1.15)
        case .quote(let blocks):
            HStack(alignment: .top, spacing: fontSize * 0.7) {
                RoundedRectangle(cornerRadius: 1.5).fill(.tertiary).frame(width: 3)
                VStack(alignment: .leading, spacing: fontSize * 0.6) {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                        BlockView(block: block, fontSize: fontSize)
                    }
                }
            }
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: fontSize * 0.35) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: fontSize * 0.5) {
                        Text(verbatim: ordered ? "\(start + index)." : "•")
                            .font(.system(size: fontSize).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: fontSize * (ordered ? 1.5 : 0.8), alignment: .trailing)
                        VStack(alignment: .leading, spacing: fontSize * 0.35) {
                            ForEach(Array(item.enumerated()), id: \.offset) { _, block in
                                BlockView(block: block, fontSize: fontSize)
                            }
                        }
                    }
                }
            }
        case .table(let header, let rows):
            TableView(header: header, rows: rows, fontSize: fontSize)
        case .image(let alt, let source):
            MediaImage(source: source, alt: alt)
        case .rule:
            Divider()
        }
    }

    private func headingScale(_ level: Int) -> CGFloat {
        switch level {
        case 1: 1.5
        case 2: 1.3
        case 3: 1.15
        default: 1.05
        }
    }
}

/// Inline markdown with formulas set into the line of text.
struct InlineText: View {
    @Environment(\.colorScheme) private var colorScheme
    let content: InlineContent
    let fontSize: CGFloat

    var body: some View {
        text.font(.system(size: fontSize)).lineSpacing(fontSize * 0.2)
    }

    private var text: Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        var attributed = (try? AttributedString(markdown: content.markdown, options: options))
            ?? AttributedString(content.markdown)
        for run in attributed.runs where run.inlinePresentationIntent?.contains(.code) == true {
            attributed[run.range].font = .system(size: fontSize * 0.9, design: .monospaced)
            attributed[run.range].backgroundColor = Color.primary.opacity(0.08)
        }
        guard !content.math.isEmpty else { return Text(attributed) }

        // Walk the string, swapping each placeholder character for its formula.
        var result = Text(verbatim: "")
        var segmentStart = attributed.startIndex
        var index = attributed.startIndex
        while index < attributed.endIndex {
            let next = attributed.characters.index(after: index)
            if let mathIndex = InlineContent.mathIndex(of: attributed.characters[index]),
               mathIndex < content.math.count {
                if segmentStart < index {
                    result = Text("\(result)\(Text(AttributedString(attributed[segmentStart..<index])))")
                }
                let emphasised = attributed[index..<next].runs.first?
                    .inlinePresentationIntent?.contains(.stronglyEmphasized) ?? false
                result = Text("\(result)\(formula(content.math[mathIndex], emphasised: emphasised))")
                segmentStart = next
            }
            index = next
        }
        if segmentStart < attributed.endIndex {
            result = Text("\(result)\(Text(AttributedString(attributed[segmentStart...])))")
        }
        return result
    }

    private func formula(_ math: InlineContent.Math, emphasised: Bool) -> Text {
        // A bold formula is a revealed cloze answer; draw it in the accent colour so it
        // stands out the way bold text does.
        guard let rendered = MathRenderer.render(
            math.latex, fontSize: fontSize * 1.1, display: math.display,
            ink: emphasised ? .accent : .text, scheme: colorScheme)
        else {
            return Text(verbatim: "$\(math.latex)$")
                .font(.system(size: fontSize * 0.9, design: .monospaced))
                .foregroundStyle(.red)
        }
        return Text(Image(nsImage: rendered.image))
            .baselineOffset(-rendered.descent)
            .accessibilityLabel(Text(verbatim: math.latex))
    }
}

private struct MathBlockView: View {
    @Environment(\.colorScheme) private var colorScheme
    let latex: String
    let fontSize: CGFloat

    var body: some View {
        if let rendered = MathRenderer.render(latex, fontSize: fontSize, display: true, scheme: colorScheme) {
            let image = Image(nsImage: rendered.image)
                .accessibilityLabel(Text(verbatim: latex))
            ViewThatFits(in: .horizontal) {
                image
                ScrollView(.horizontal) { image }
            }
            .frame(maxWidth: .infinity)
        } else {
            VStack(spacing: 4) {
                Text(verbatim: latex)
                    .font(.system(size: fontSize * 0.8, design: .monospaced))
                Text("This formula can't be displayed. Check the LaTeX.")
                    .font(.caption)
            }
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct TableView: View {
    let header: [InlineContent]
    let rows: [[InlineContent]]
    let fontSize: CGFloat

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: fontSize * 1.4, verticalSpacing: fontSize * 0.5) {
            GridRow {
                ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                    InlineText(content: cell, fontSize: fontSize).fontWeight(.semibold)
                }
            }
            Divider()
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                        InlineText(content: cell, fontSize: fontSize)
                    }
                }
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// An image from the collection's media folder, or from the web.
private struct MediaImage: View {
    @Environment(AppModel.self) private var model
    let source: String
    let alt: String

    var body: some View {
        Group {
            if let url = URL(string: source), let scheme = url.scheme, ["http", "https"].contains(scheme) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFit()
                    case .failure: missing
                    default: ProgressView().controlSize(.small)
                    }
                }
            } else if let image = localImage {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: image.size.width, maxHeight: min(image.size.height, 360))
            } else {
                missing
            }
        }
        .frame(maxHeight: 360)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel(alt.isEmpty ? "Image" : alt)
    }

    private var localImage: NSImage? {
        // Only the file name is used, so a note can't point outside the media folder.
        let name = (source as NSString).lastPathComponent
        guard !name.isEmpty, let folder = model.vault?.mediaDirectory else { return nil }
        return NSImage(contentsOf: folder.appendingPathComponent(name))
    }

    private var missing: some View {
        Label(alt.isEmpty ? "Image not found" : alt, systemImage: "photo")
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}
