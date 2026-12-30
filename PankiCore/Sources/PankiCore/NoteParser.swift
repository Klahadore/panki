import Foundation

/// One side-pair produced by a note.
public struct CardFace: Hashable, Sendable {
    public var ordinal: Int
    public var front: String
    public var back: String
    /// A cloze answer replaces the question; a basic answer is shown under it.
    public var isCloze: Bool
}

/// Turns the markdown a user typed into cards.
///
/// Basic card: front, a line containing only `---`, then back. A last line made only of
/// `#tags` holds the note's tags and is not part of either side.
/// Cloze: wrap anything in `{{…}}`; each one becomes its own card. `{{c1::…}}` numbers
/// them by hand (same number = hidden together) and `{{…::hint}}` adds a hint.
public enum NoteParser {
    public static let separator = "---"

    /// Splits at the first line that is exactly `---`. Lines inside code fences don't count.
    public static func split(_ text: String) -> (front: String, back: String?) {
        let content = content(text)
        let lines = content.components(separatedBy: "\n")
        var inFence = false
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle() }
            if !inFence, trimmed == separator, index > 0 {
                let front = lines[..<index].joined(separator: "\n")
                let back = lines[(index + 1)...].joined(separator: "\n")
                return (front.trimmed, back.trimmed)
            }
        }
        return (content.trimmed, nil)
    }

    /// The note's tags, such as ["biology/immunology"], from its last line.
    public static func tags(_ text: String) -> [String] {
        tagLine(in: body(text))?.tags ?? []
    }

    /// The text that makes the card: no front matter and no tags line.
    static func content(_ text: String) -> String {
        let body = body(text)
        guard let found = tagLine(in: body) else { return body }
        return body.components(separatedBy: "\n")[..<found.index].joined(separator: "\n")
    }

    /// The last line with anything on it, if it holds only tags.
    private static func tagLine(in body: String) -> (index: Int, tags: [String])? {
        let lines = body.components(separatedBy: "\n")
        guard let index = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              let tags = Tags.parseLine(lines[index]) else { return nil }
        return (index, tags)
    }

    /// The text without YAML front matter. A leading `---` block of `key: value` lines is
    /// skipped so that files can carry metadata for other tools, such as Obsidian tags.
    public static func body(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == separator,
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == separator })
        else { return text }
        let looksLikeYAML = lines[1..<end].allSatisfy { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty || trimmed.contains(":") || trimmed.hasPrefix("-") || trimmed.hasPrefix("#")
        }
        guard looksLikeYAML else { return text }
        return lines[(end + 1)...].joined(separator: "\n")
    }

    /// A note's text as the pieces an editor shows: the front and the back, plus any
    /// front matter, which is kept as it is.
    public static func fields(_ text: String) -> (header: String, front: String, back: String, tags: [String]) {
        let header = String(text.dropLast(body(text).count))
        let (front, back) = split(text)
        return (header, front, back ?? "", tags(text))
    }

    /// Puts the pieces back together as the text of a note file. A back is optional,
    /// since a cloze note doesn't need one.
    public static func compose(header: String = "", front: String, back: String, tags: [String] = []) -> String {
        let back = back.trimmed
        let front = escapingSeparators(front.trimmed)
        var text = back.isEmpty ? front : "\(front)\n\(separator)\n\(back)"
        let tagLine = Tags.line(tags)
        if !tagLine.isEmpty { text += "\n\n" + tagLine }
        return header + text
    }

    /// A `---` line in the front would be read as the end of the front. `***` draws the
    /// same horizontal rule without that meaning.
    private static func escapingSeparators(_ front: String) -> String {
        var inFence = false
        return front.components(separatedBy: "\n").map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle() }
            return !inFence && trimmed == separator ? "***" : line
        }.joined(separator: "\n")
    }

    /// The cards this note makes. Empty means the text isn't a complete card yet.
    public static func faces(_ text: String) -> [CardFace] {
        let (front, back) = split(text)
        guard !front.isEmpty else { return [] }

        let clozes = clozes(in: front)
        if !clozes.isEmpty {
            let numbers = Array(Set(clozes.map(\.number))).sorted()
            return numbers.map { number in
                var answer = render(front, clozes, target: number, reveal: true)
                if let back, !back.isEmpty { answer += "\n\n" + back }
                return CardFace(
                    ordinal: number,
                    front: render(front, clozes, target: number, reveal: false),
                    back: answer,
                    isCloze: true
                )
            }
        }

        guard let back, !back.isEmpty else { return [] }
        return [CardFace(ordinal: 0, front: front, back: back, isCloze: false)]
    }

    /// One-line title and subtitle for showing a note in a list.
    public static func summary(_ text: String) -> (title: String, subtitle: String) {
        let (front, back) = split(text)
        let found = clozes(in: front)
        let plain = found.isEmpty ? front : render(front, found, target: nil, reveal: true)
        return (firstLine(plain), firstLine(back ?? ""))
    }

    // MARK: - Cloze

    struct Cloze {
        enum Context { case text, code, math }
        var range: Range<String.Index>
        var number: Int
        var text: String
        var hint: String?
        var context: Context
    }

    /// Finds `{{…}}` markers. Braces inside a cloze are matched, so LaTeX such as
    /// `{{c1::\frac{a}{b}}}` works. Inside math or code only numbered clozes count,
    /// because `{{` is ordinary syntax there (`e^{{x}}`).
    static func clozes(in text: String) -> [Cloze] {
        let spans = InlineScanner.spans(in: text)
        var clozes: [Cloze] = []
        var explicit = Set<Int>()
        var search = text.startIndex

        while let open = text.range(of: "{{", range: search..<text.endIndex) {
            guard let close = closingBraces(text, from: open.upperBound) else { break }
            let body = text[open.upperBound..<close.lowerBound]
            let context: Cloze.Context
            switch spans.first(where: { $0.range.contains(open.lowerBound) })?.kind {
            case .math: context = .math
            case .code: context = .code
            case nil: context = .text
            }

            var content = body
            var number: Int?
            if content.hasPrefix("c"), let separator = content.range(of: "::"),
               let value = Int(content[content.index(after: content.startIndex)..<separator.lowerBound]) {
                number = value
                content = content[separator.upperBound...]
            }
            guard !content.trimmed.isEmpty, number != nil || context == .text else {
                search = open.upperBound
                continue
            }
            if let number { explicit.insert(number) }

            var hint: String?
            if let separator = topLevelSeparator(content) {
                hint = String(content[separator.upperBound...])
                content = content[..<separator.lowerBound]
            }
            clozes.append(Cloze(
                range: open.lowerBound..<close.upperBound, number: number ?? 0,
                text: String(content), hint: hint, context: context))
            search = close.upperBound
        }

        // Unnumbered clozes take the numbers that hand-numbered ones haven't used.
        var next = 1
        for index in clozes.indices where clozes[index].number == 0 {
            while explicit.contains(next) { next += 1 }
            clozes[index].number = next
            next += 1
        }
        return clozes
    }

    /// The `}}` that closes a cloze, skipping over balanced `{…}` pairs inside it.
    private static func closingBraces(_ text: String, from start: String.Index) -> Range<String.Index>? {
        var depth = 0
        var index = start
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if character == "\\" {
                index = text.index(index, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
                continue
            }
            if character == "{" {
                depth += 1
            } else if character == "}" {
                if depth > 0 {
                    depth -= 1
                } else if next < text.endIndex, text[next] == "}" {
                    return index..<text.index(after: next)
                }
            }
            index = next
        }
        return nil
    }

    /// The first `::` that isn't inside braces, which separates a cloze from its hint.
    private static func topLevelSeparator(_ content: Substring) -> Range<Substring.Index>? {
        var depth = 0
        var index = content.startIndex
        while index < content.endIndex {
            let character = content[index]
            if character == "{" { depth += 1 }
            if character == "}" { depth = max(depth - 1, 0) }
            if character == ":", depth == 0 {
                let next = content.index(after: index)
                if next < content.endIndex, content[next] == ":", index > content.startIndex {
                    return index..<content.index(after: next)
                }
            }
            index = content.index(after: index)
        }
        return nil
    }

    /// Replaces every cloze marker. The target is hidden (or highlighted when revealed);
    /// the others show as plain text.
    private static func render(_ text: String, _ clozes: [Cloze], target: Int?, reveal: Bool) -> String {
        var result = text
        for cloze in clozes.reversed() {
            let replacement: String
            if cloze.number != target {
                replacement = cloze.text
            } else {
                let hint = cloze.hint?.trimmed
                switch cloze.context {
                case .text:
                    replacement = reveal ? "**\(cloze.text.trimmed)**" : "**[\(hint ?? "...")]**"
                case .code:
                    replacement = reveal ? cloze.text : "[\(hint ?? "...")]"
                case .math:
                    replacement = reveal
                        ? "\\boxed{\(cloze.text)}"
                        : "\\boxed{\(hint.map { "\\text{\($0)}" } ?? "\\ldots")}"
                }
            }
            result.replaceSubrange(cloze.range, with: replacement)
        }
        return result
    }

    private static func firstLine(_ text: String) -> String {
        for line in text.components(separatedBy: "\n") {
            var candidate = line.trimmed
            while let first = candidate.first, "#>".contains(first) { candidate.removeFirst() }
            candidate = candidate.trimmed
            if !candidate.isEmpty, !candidate.hasPrefix("```") { return candidate }
        }
        return ""
    }
}

extension StringProtocol {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
