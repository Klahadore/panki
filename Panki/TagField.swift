import AppKit
import PankiCore
import SwiftUI

/// The small tags box. Tags show as `#tag` tokens; you type them without the `#`.
/// A menu of matching tags appears as you type, Space, comma or Return finishes a tag,
/// and the last level of a nested tag is enough to name it.
struct TagField: NSViewRepresentable {
    @Binding var tags: [String]
    /// Every tag already in use, for completion.
    var known: [String]
    /// Change this value to move keyboard focus into the field.
    var focusToken = 0
    var onSubmit: () -> Void = {}
    var onCancel: (() -> Void)?
    var onTab: (() -> Void)?
    var onBacktab: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> TagTokenField {
        let field = TagTokenField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = "Tags"
        field.tokenizingCharacterSet = CharacterSet(charactersIn: ", ")
        field.completionDelay = 0
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setAccessibilityLabel("Tags")
        field.objectValue = tags
        context.coordinator.reported = tags
        context.coordinator.committed = tags
        return field
    }

    func updateNSView(_ field: TagTokenField, context: Context) {
        context.coordinator.parent = self
        field.onSubmit = onSubmit
        // Only replace the field's contents for a change that came from outside it,
        // or a tag half-typed would be lost.
        if context.coordinator.reported != tags {
            context.coordinator.reported = tags
            context.coordinator.committed = tags
            field.objectValue = tags
        }
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
    }

    final class Coordinator: NSObject, NSTokenFieldDelegate {
        var parent: TagField
        var reported: [String] = []
        /// The tags that are finished tokens, as opposed to text still being typed.
        var committed: [String] = []
        var focusToken: Int

        init(_ parent: TagField) {
            self.parent = parent
            focusToken = parent.focusToken
        }

        /// The field's tags, counting text that is still being typed.
        private func current(_ field: NSTokenField) -> [String] {
            let values = (field.objectValue as? [Any] ?? []).compactMap { $0 as? String }
            return Tags.unique(values.compactMap { Tags.resolve($0, known: parent.known) })
        }

        private func report(_ field: NSTokenField) {
            let tags = current(field)
            // A token the user deleted is no longer there to clash with.
            committed.removeAll { !tags.contains($0) }
            guard tags != reported else { return }
            reported = tags
            parent.tags = tags
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTokenField { report(field) }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            if let field = notification.object as? NSTokenField { report(field) }
        }

        func tokenField(
            _ tokenField: NSTokenField, completionsForSubstring substring: String, indexOfToken tokenIndex: Int,
            indexOfSelectedItem selectedIndex: UnsafeMutablePointer<Int>?
        ) -> [Any]? {
            let matches = Tags.completions(for: substring, known: parent.known, excluding: committed)
            // Selecting an item fills it in as you type, which only reads well when it
            // starts with what was typed. Other matches wait in the menu.
            let typed = (Tags.normalize(substring) ?? "").lowercased()
            selectedIndex?.pointee = matches.first?.lowercased().hasPrefix(typed) == true ? 0 : -1
            return matches
        }

        func tokenField(_ tokenField: NSTokenField, representedObjectForEditing editingString: String) -> Any? {
            Tags.resolve(editingString, known: parent.known) ?? ""
        }

        func tokenField(_ tokenField: NSTokenField, shouldAdd tokens: [Any], at index: Int) -> [Any] {
            // Leave out what isn't a tag and what is already in the box.
            var seen = Set(committed.map { $0.lowercased() })
            let accepted = tokens.compactMap { $0 as? String }.compactMap(Tags.normalize)
                .filter { seen.insert($0.lowercased()).inserted }
            committed.insert(contentsOf: accepted, at: min(max(index, 0), committed.count))
            return accepted
        }

        func tokenField(_ tokenField: NSTokenField, displayStringForRepresentedObject representedObject: Any) -> String? {
            (representedObject as? String).map { "#\($0)" }
        }

        func tokenField(_ tokenField: NSTokenField, editingStringForRepresentedObject representedObject: Any) -> String? {
            representedObject as? String
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertTab(_:)):
                guard let onTab = parent.onTab else { return false }
                finish(control)
                onTab()
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                guard let onBacktab = parent.onBacktab else { return false }
                finish(control)
                onBacktab()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                guard let onCancel = parent.onCancel else { return false }
                onCancel()
                return true
            default:
                return false
            }
        }

        /// Turns whatever is still being typed into a tag before focus moves on.
        private func finish(_ control: NSControl) {
            guard let field = control as? NSTokenField else { return }
            let tags = current(field)
            field.objectValue = tags
            reported = tags
            committed = tags
            if parent.tags != tags { parent.tags = tags }
        }
    }
}

final class TagTokenField: NSTokenField {
    var onSubmit: (() -> Void)?

    private static let returnKey: UInt16 = 36
    private static let keypadEnterKey: UInt16 = 76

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
