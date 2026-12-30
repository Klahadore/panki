import AppKit
import PankiCore
import SwiftUI
import UniformTypeIdentifiers

/// A plain-text editor for markdown. Brackets and quotes close themselves, ⌘↩ submits, Tab and ⇧Tab move to the neighbouring
/// field, Esc cancels (or leaves the field), and pasting an image stores it and inserts a
/// markdown image link.
struct MarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    /// Change this value to move keyboard focus into the editor.
    var focusToken = 0
    var autofocus = false
    var label = "Card text"
    var onSubmit: () -> Void = {}
    var onCancel: (() -> Void)?
    /// Called for Tab and ⇧Tab. Without these the keys do what the system does.
    var onTab: (() -> Void)?
    var onBacktab: (() -> Void)?
    /// Stores image data with the given file extension and returns its file name.
    var saveImage: ((Data, String) -> String?)?

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, focusToken: focusToken) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let textView = EditorTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 14)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 9, height: 12)
        // Smart dashes would turn the --- separator into an em dash.
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(label)
        textView.string = text
        scroll.documentView = textView

        if autofocus { focus(textView) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? EditorTextView else { return }
        context.coordinator.text = $text
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        textView.onTab = onTab
        textView.onBacktab = onBacktab
        textView.saveImage = saveImage
        if textView.string != text {
            textView.string = text
            // Undo steps recorded against the old text can't be applied to the new one.
            if let storage = textView.textStorage {
                textView.undoManager?.removeAllActions(withTarget: storage)
            }
        }
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            focus(textView)
        }
    }

    private func focus(_ textView: NSTextView) {
        DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var focusToken: Int

        init(text: Binding<String>, focusToken: Int) {
            self.text = text
            self.focusToken = focusToken
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
        }
    }
}

final class EditorTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onTab: (() -> Void)?
    var onBacktab: (() -> Void)?
    var saveImage: ((Data, String) -> String?)?

    private static let returnKey: UInt16 = 36
    private static let keypadEnterKey: UInt16 = 76

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if window?.firstResponder === self, modifiers == .command,
           event.keyCode == Self.returnKey || event.keyCode == Self.keypadEnterKey {
            onSubmit?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // Brackets and quotes close themselves; see AutoPair.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
        guard !hasMarkedText(), let typed = string as? String,
              let edit = AutoPair.typing(typed, in: self.string, selection: range)
        else { return super.insertText(string, replacementRange: replacementRange) }
        apply(edit)
    }

    override func deleteBackward(_ sender: Any?) {
        guard !hasMarkedText(), let edit = AutoPair.deletingBackward(in: string, selection: selectedRange())
        else { return super.deleteBackward(sender) }
        apply(edit)
    }

    private func apply(_ edit: AutoPair.Edit) {
        if edit.range.length > 0 || !edit.replacement.isEmpty {
            super.insertText(edit.replacement, replacementRange: edit.range)
        }
        setSelectedRange(edit.selection)
    }

    // ⌥Tab still types a tab character.
    override func insertTab(_ sender: Any?) {
        if let onTab { onTab() } else { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        if let onBacktab { onBacktab() } else { super.insertBacktab(sender) }
    }

    override func cancelOperation(_ sender: Any?) {
        if let onCancel {
            onCancel()
        } else {
            window?.makeFirstResponder(nil)
        }
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.readablePasteboardTypes + [.png, .tiff, .fileURL]
    }

    override func paste(_ sender: Any?) {
        if let markdown = imageMarkdown(from: .general) {
            insertText(markdown, replacementRange: selectedRange())
        } else {
            pasteAsPlainText(sender)
        }
    }

    /// If the pasteboard holds an image (copied file or image data), stores it and
    /// returns the markdown that shows it.
    private func imageMarkdown(from pasteboard: NSPasteboard) -> String? {
        guard let saveImage else { return nil }

        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingContentsConformToTypes: [UTType.image.identifier]]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            let links = urls.compactMap { url -> String? in
                guard url.isFileURL, let data = try? Data(contentsOf: url),
                      let name = saveImage(data, url.pathExtension.isEmpty ? "png" : url.pathExtension)
                else { return nil }
                return "![](\(name))"
            }
            return links.isEmpty ? nil : links.joined(separator: "\n")
        }

        // Text that happens to come with an image representation should paste as text.
        guard pasteboard.string(forType: .string) == nil else { return nil }
        if let png = pasteboard.data(forType: .png), let name = saveImage(png, "png") {
            return "![](\(name))"
        }
        if let tiff = pasteboard.data(forType: .tiff),
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
           let name = saveImage(png, "png") {
            return "![](\(name))"
        }
        return nil
    }
}
