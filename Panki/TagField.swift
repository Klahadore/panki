import AppKit
import PankiCore
import SwiftUI

/// The small tags box. Finished tags sit in a row as pills; you type the next one after
/// them, without a `#`. Matching tags are listed underneath as you type: Return or Tab
/// takes the highlighted one, and Space or a comma keeps exactly what you typed.
struct TagField: View {
    @Binding var tags: [String]
    /// The tag being typed, not yet finished. Whoever saves the card should count it.
    @Binding var typed: String
    /// Every tag already in use, for suggestions.
    var known: [String]
    /// Change this value to move keyboard focus into the field.
    var focusToken = 0
    var onSubmit: () -> Void = {}
    var onCancel: (() -> Void)?
    var onTab: (() -> Void)?
    var onBacktab: (() -> Void)?

    @State private var highlighted = 0
    @State private var focused = false
    /// Escape hides the list until the text changes.
    @State private var hidden = false

    private var suggestions: [String] {
        guard focused, !hidden, !typed.isEmpty else { return [] }
        return Array(Tags.completions(for: typed, known: known, excluding: tags).prefix(8))
    }

    var body: some View {
        let suggestions = suggestions
        HStack(spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                Text(tag)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .foregroundStyle(Color.accentColor)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .fixedSize()
                    .accessibilityLabel("Tag \(tag)")
            }
            TagInput(
                text: $typed, placeholder: tags.isEmpty ? "Tags" : "", focusToken: focusToken,
                onFocus: { isFocused in
                    focused = isFocused
                    if !isFocused { add(typed) }
                },
                onKey: handle
            )
            .frame(minWidth: 60, maxWidth: .infinity)
            .anchorPreference(key: TagMenuKey.self, value: .bounds) { anchor in
                suggestions.isEmpty ? nil : TagMenu(
                    anchor: anchor, typed: typed, suggestions: suggestions,
                    highlighted: min(highlighted, suggestions.count - 1),
                    highlight: { highlighted = $0 }, pick: pick)
            }
        }
        .onChange(of: typed) { _, text in
            hidden = false
            highlighted = 0
            // A space or comma finishes a tag as typed.
            guard text.contains(where: Self.isSeparator) else { return }
            let pieces = text.split(omittingEmptySubsequences: false, whereSeparator: Self.isSeparator).map(String.init)
            for piece in pieces.dropLast() { add(piece, clear: false) }
            typed = pieces.last ?? ""
        }
    }

    private static func isSeparator(_ character: Character) -> Bool {
        character == " " || character == ","
    }

    private func handle(_ key: TagInput.Key) -> Bool {
        let suggestions = suggestions
        switch key {
        case .down, .up:
            guard !suggestions.isEmpty else { return false }
            let step = key == .down ? 1 : -1
            highlighted = (min(highlighted, suggestions.count - 1) + step + suggestions.count) % suggestions.count
            return true
        case .accept:
            if suggestions.isEmpty { add(typed) } else { pick(suggestions[min(highlighted, suggestions.count - 1)]) }
            return true
        case .tab:
            // With the list open, Tab takes the highlighted tag; otherwise it moves on.
            if !suggestions.isEmpty {
                pick(suggestions[min(highlighted, suggestions.count - 1)])
                return true
            }
            guard let onTab else { return false }
            add(typed)
            onTab()
            return true
        case .backtab:
            guard let onBacktab else { return false }
            add(typed)
            onBacktab()
            return true
        case .cancel:
            if !suggestions.isEmpty {
                hidden = true
                return true
            }
            guard let onCancel else { return false }
            onCancel()
            return true
        case .deleteWhenEmpty:
            guard !tags.isEmpty else { return false }
            tags.removeLast()
            return true
        case .submit:
            onSubmit()
            return true
        }
    }

    /// Adds what was typed, as the tag it stands for.
    private func add(_ text: String, clear: Bool = true) {
        if let tag = Tags.resolve(text, known: known) { append(tag) }
        if clear, !typed.isEmpty { typed = "" }
    }

    private func pick(_ tag: String) {
        append(tag)
        typed = ""
    }

    private func append(_ tag: String) {
        if !tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { tags.append(tag) }
    }
}

// MARK: - The list of suggestions

/// What the list of suggestions needs, handed up to whichever view has room to draw it:
/// the tags box sits inside a clipped card, and the list has to hang below it.
struct TagMenu {
    var anchor: Anchor<CGRect>
    var typed: String
    var suggestions: [String]
    var highlighted: Int
    var highlight: (Int) -> Void
    var pick: (String) -> Void
}

struct TagMenuKey: PreferenceKey {
    static let defaultValue: TagMenu? = nil
    static func reduce(value: inout TagMenu?, nextValue: () -> TagMenu?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// Draws the tag suggestions of any tags box inside this view, just below the box.
    func tagMenu() -> some View {
        overlayPreferenceValue(TagMenuKey.self) { menu in
            GeometryReader { proxy in
                if let menu {
                    let box = proxy[menu.anchor]
                    TagMenuView(menu: menu)
                        .fixedSize()
                        .offset(x: box.minX - 10, y: box.maxY + 6)
                }
            }
        }
    }
}

private struct TagMenuView: View {
    var menu: TagMenu

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(menu.suggestions.enumerated()), id: \.element) { index, tag in
                label(tag)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(minWidth: 150, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        index == menu.highlighted ? Color.primary.opacity(0.1) : .clear,
                        in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                    .onHover { if $0 { menu.highlight(index) } }
                    .onTapGesture { menu.pick(tag) }
                    .accessibilityAddTraits(.isButton)
            }
        }
        .padding(4)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tag suggestions")
    }

    /// The tag, with the part that was typed in bold.
    private func label(_ tag: String) -> Text {
        guard let range = Tags.matchRange(of: menu.typed, in: tag) else { return Text(tag) }
        return Text(tag[..<range.lowerBound])
            + Text(tag[range]).fontWeight(.bold)
            + Text(tag[range.upperBound...])
    }
}

// MARK: - The text being typed

/// A bare text field that reports the keys the tags box cares about.
private struct TagInput: NSViewRepresentable {
    enum Key { case up, down, accept, tab, backtab, cancel, deleteWhenEmpty, submit }

    @Binding var text: String
    var placeholder: String
    var focusToken: Int
    var onFocus: (Bool) -> Void
    /// Returns whether the key was used.
    var onKey: (Key) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> TagTextField {
        let field = TagTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setAccessibilityLabel("Tags")
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: TagTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        field.onSubmit = { [weak coordinator] in _ = coordinator?.parent.onKey(.submit) }
        field.onFocus = { [weak coordinator] in coordinator?.parent.onFocus(true) }
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        if field.stringValue != text { field.stringValue = text }
        if coordinator.focusToken != focusToken {
            coordinator.focusToken = focusToken
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TagInput
        var focusToken: Int

        init(_ parent: TagInput) {
            self.parent = parent
            focusToken = parent.focusToken
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if parent.text != field.stringValue { parent.text = field.stringValue }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.onFocus(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)): parent.onKey(.down)
            case #selector(NSResponder.moveUp(_:)): parent.onKey(.up)
            case #selector(NSResponder.insertNewline(_:)): parent.onKey(.accept)
            case #selector(NSResponder.insertTab(_:)): parent.onKey(.tab)
            case #selector(NSResponder.insertBacktab(_:)): parent.onKey(.backtab)
            case #selector(NSResponder.cancelOperation(_:)): parent.onKey(.cancel)
            case #selector(NSResponder.deleteBackward(_:)):
                textView.string.isEmpty && parent.onKey(.deleteWhenEmpty)
            default: false
            }
        }
    }
}

private final class TagTextField: NSTextField {
    var onSubmit: (() -> Void)?
    var onFocus: (() -> Void)?

    private static let returnKey: UInt16 = 36
    private static let keypadEnterKey: UInt16 = 76

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if currentEditor() != nil, modifiers == .command,
           event.keyCode == Self.returnKey || event.keyCode == Self.keypadEnterKey {
            onSubmit?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
