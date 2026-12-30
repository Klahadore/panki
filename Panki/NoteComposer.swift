import PankiCore
import SwiftUI

/// The one place cards are written: a markdown field with a live preview underneath.
/// Used in the deck view to add cards and wherever a card is edited.
struct NoteComposer: View {
    @Environment(AppModel.self) private var model
    @Binding var text: String
    var focusToken = 0
    var autofocus = false
    var submitTitle = "Add"
    var onSubmit: () -> Void
    var onCancel: (() -> Void)?
    var onDelete: (() -> Void)?

    private var faces: [CardFace] { NoteParser.faces(text) }
    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            MarkdownEditor(
                text: $text, focusToken: focusToken, autofocus: autofocus,
                onSubmit: submit, onCancel: onCancel,
                saveImage: { data, fileExtension in model.saveImage(data, fileExtension: fileExtension) }
            )
            .frame(height: editorHeight)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Question\n---\nAnswer")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }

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
    }

    private func submit() {
        guard !faces.isEmpty else { return }
        onSubmit()
    }

    /// Grows with the text, up to a point; after that the field scrolls.
    private var editorHeight: CGFloat {
        let lines = max(text.components(separatedBy: "\n").count, 3)
        return min(CGFloat(lines) * 18 + 30, 300)
    }

    private var hint: String {
        if isEmpty {
            return "Write the front, a line with only ---, then the back. Or wrap words in {{braces}} to hide them. Markdown and $LaTeX$ work."
        }
        if faces.isEmpty {
            return "Add a line with only --- followed by the answer, or wrap words in {{braces}}."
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
            MarkdownView(text: NoteParser.split(text).front)
        }
    }
}
