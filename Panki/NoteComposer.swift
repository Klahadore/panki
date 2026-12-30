import PankiCore
import SwiftUI

/// The one place cards are written: a box for the front, a box for the back and a small
/// one for tags, with a live preview underneath. Tab moves between the boxes. Used in the deck view to add
/// cards and wherever a card is edited.
///
/// `text` is the note as it is saved: front, a `---` line, back, then a line of `#tags`.
struct NoteComposer: View {
    @Environment(AppModel.self) private var model
    @Binding var text: String
    var focusToken = 0
    var autofocus = false
    var submitTitle = "Add"
    var onSubmit: () -> Void
    var onCancel: (() -> Void)?
    var onDelete: (() -> Void)?

    /// Front matter of the note being edited, kept so that saving doesn't drop it.
    @State private var header = ""
    @State private var front = ""
    @State private var back = ""
    @State private var tags: [String] = []
    /// A tag typed into the tags box but not finished with Space or Return.
    @State private var pendingTag = ""
    @State private var knownTags: [String] = []
    @State private var frontFocus = 0
    @State private var backFocus = 0
    @State private var tagsFocus = 0

    private var faces: [CardFace] { NoteParser.faces(text) }
    private func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isEmpty: Bool { isBlank(front) && isBlank(back) }

    var body: some View {
        VStack(spacing: 0) {
            field(
                $front, placeholder: "Front", focusToken: focusToken + frontFocus, autofocus: autofocus,
                onTab: { backFocus += 1 }, onBacktab: { tagsFocus += 1 })
            Divider()
            field(
                $back, placeholder: "Back", focusToken: backFocus, autofocus: false,
                onTab: { tagsFocus += 1 }, onBacktab: { frontFocus += 1 })
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "number")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                TagField(
                    tags: $tags, typed: $pendingTag, known: knownTags, focusToken: tagsFocus,
                    onSubmit: submit, onCancel: onCancel,
                    onTab: { frontFocus += 1 }, onBacktab: { backFocus += 1 })
            }
            .padding(.horizontal, 14)
            .frame(height: 32)

            if !isEmpty {
                Divider()
                preview
                    .padding(20)
                    .frame(maxWidth: .infinity)
                    .background(.background.secondary.opacity(0.5))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Preview")
            }

            Divider()
            HStack(spacing: 10) {
                Text(hint)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                if let onDelete {
                    Button("Delete", role: .destructive, action: onDelete)
                }
                if let onCancel {
                    Button("Cancel", action: onCancel)
                }
                Button(action: submit) {
                    Text("\(submitTitle)  ⌘↩")
                }
                .buttonStyle(.borderedProminent)
                .disabled(faces.isEmpty)
                .accessibilityLabel(submitTitle)
            }
            .padding(10)
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
        // Outside the clipping, and above whatever comes after, so the list can hang down.
        .tagMenu()
        .zIndex(1)
        .onAppear(perform: load)
        .onChange(of: text) { _, _ in load() }
        .onChange(of: front) { _, _ in store() }
        .onChange(of: back) { _, _ in store() }
        .onChange(of: tags) { _, _ in store() }
        .task(id: model.tagRevision) { knownTags = model.knownTags() }
    }

    private func field(
        _ value: Binding<String>, placeholder: String, focusToken: Int, autofocus: Bool,
        onTab: @escaping () -> Void, onBacktab: @escaping () -> Void
    ) -> some View {
        MarkdownEditor(
            text: value, focusToken: focusToken, autofocus: autofocus, label: placeholder,
            onSubmit: submit, onCancel: onCancel, onTab: onTab, onBacktab: onBacktab,
            saveImage: { data, fileExtension in model.saveImage(data, fileExtension: fileExtension) }
        )
        .frame(height: height(for: value.wrappedValue))
        .overlay(alignment: .topLeading) {
            if value.wrappedValue.isEmpty {
                Text(placeholder)
                    .font(.system(size: 14))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Takes the boxes' contents from `text`, unless they already say the same thing:
    /// while typing, the boxes are ahead of it by a trailing space or newline.
    private func load() {
        guard text != composed else { return }
        (header, front, back, tags) = NoteParser.fields(text)
    }

    private func store() {
        if text != composed { text = composed }
    }

    private var composed: String {
        isEmpty ? "" : NoteParser.compose(header: header, front: front, back: back, tags: tags)
    }

    private func submit() {
        guard !faces.isEmpty else { return }
        // A tag still being typed belongs to this card, not the next one.
        if let tag = Tags.resolve(pendingTag, known: knownTags),
           !tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            tags.append(tag)
        }
        pendingTag = ""
        store()
        onSubmit()
        // Ready for the next card.
        frontFocus += 1
    }

    /// Grows with the text, up to a point; after that the box scrolls.
    private func height(for value: String) -> CGFloat {
        let lines = max(value.components(separatedBy: "\n").count, 2)
        return min(CGFloat(lines) * 18 + 26, 220)
    }

    private var hint: String {
        if isEmpty {
            return "Tab moves between the boxes. Or wrap words in {{braces}} to hide them. Markdown and $LaTeX$ work."
        }
        if faces.isEmpty {
            return isBlank(front)
                ? "Write the front."
                : "Write the back, or wrap words in the front in {{braces}}."
        }
        return faces.count == 1 ? "1 card" : "\(faces.count) cards"
    }

    @ViewBuilder
    private var preview: some View {
        if let face = faces.first {
            if face.isCloze {
                MarkdownView(text: face.back)
            } else {
                VStack(spacing: 14) {
                    MarkdownView(text: face.front)
                    Divider()
                    MarkdownView(text: face.back)
                }
            }
        } else {
            MarkdownView(text: isBlank(front) ? back : front)
        }
    }
}
