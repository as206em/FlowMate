import SwiftUI
import AppKit

/// Lets the toolbar reach the editor's text view to edit at the selection.
@MainActor
final class MarkdownEditorProxy {
    fileprivate weak var textView: NSTextView?

    /// Applies a toolbar edit at the current selection, undoable, and keeps the editor focused.
    func apply(_ action: MarkdownEdit.Action) {
        guard let textView else { return }
        let change = MarkdownEdit.change(for: action, in: textView.string, selection: textView.selectedRange())
        textView.window?.makeFirstResponder(textView)
        if textView.shouldChangeText(in: change.range, replacementString: change.replacement) {
            textView.textStorage?.replaceCharacters(in: change.range, with: change.replacement)
            textView.didChangeText()
        }
        textView.setSelectedRange(change.selection)
        textView.scrollRangeToVisible(change.selection)
    }

    func focus() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
    }

    var isAttached: Bool { textView != nil }

    // MARK: Dictation
    // Live text replaces the dictated range without undo steps and the editor is read-only
    // meanwhile. When it's final the raw words go in as one undo step and the proofread
    // version as another, so ⌘Z first brings back what you said, then removes it.

    private var splice: DictationSplice?
    /// Where the dictated text is in the editor now
    private var dictatedRange = NSRange(location: 0, length: 0)

    /// Starts dictation at the cursor (replacing the selection). - Returns: nil without an editor
    func beginDictation() -> DictationSplice? {
        guard let textView else { return nil }
        let splice = DictationSplice(base: textView.string, range: textView.selectedRange())
        self.splice = splice
        dictatedRange = splice.range
        textView.isEditable = false
        return splice
    }

    /// Shows the transcript so far. - Returns: false when the editor is gone
    @discardableResult
    func showDictation(_ text: String) -> Bool {
        guard let textView, let splice, textView.string.utf16.count >= NSMaxRange(dictatedRange) else { return false }
        let insertion = text.isEmpty ? (splice.base as NSString).substring(with: splice.range) : splice.insertion(text)
        replace(insertion, undoable: false, in: textView)
        return true
    }

    /// The final words, as one undo step. - Returns: false when the editor is gone
    @discardableResult
    func finishDictation(_ text: String) -> Bool {
        guard let textView, let splice, textView.string.utf16.count >= NSMaxRange(dictatedRange) else { return false }
        // Back to the text before dictation, then the words as one undoable edit
        replace((splice.base as NSString).substring(with: splice.range), undoable: false, in: textView)
        dictatedRange = splice.range
        replace(splice.insertion(text), undoable: true, in: textView)
        return true
    }

    /// The proofread words, as another undo step
    @discardableResult
    func proofreadDictation(_ text: String) -> Bool {
        guard let textView, let splice, textView.string.utf16.count >= NSMaxRange(dictatedRange) else { return false }
        replace(splice.insertion(text), undoable: true, in: textView)
        return true
    }

    func endDictation() {
        splice = nil
        textView?.isEditable = true
    }

    private func replace(_ string: String, undoable: Bool, in textView: NSTextView) {
        let range = dictatedRange
        if undoable {
            let wasEditable = textView.isEditable
            textView.isEditable = true
            textView.breakUndoCoalescing()
            if textView.shouldChangeText(in: range, replacementString: string) {
                textView.textStorage?.replaceCharacters(in: range, with: string)
                textView.didChangeText()
            }
            textView.breakUndoCoalescing()
            textView.isEditable = wasEditable
        } else {
            let attributed = NSAttributedString(string: string, attributes: textView.typingAttributes)
            textView.textStorage?.replaceCharacters(in: range, with: attributed)
            textView.didChangeText()
        }
        dictatedRange = NSRange(location: range.location, length: (string as NSString).length)
        textView.setSelectedRange(NSRange(location: NSMaxRange(dictatedRange), length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
    }
}

/// Monospaced Markdown editor (NSTextView) that grows with its text; the panel's scroll view does the scrolling.
struct MarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    /// Height the text needs; the caller frames the editor with it
    @Binding var height: CGFloat
    let placeholder: String
    let proxy: MarkdownEditorProxy
    /// Esc inside the editor
    var onEscape: () -> Void = {}
    /// The @ suggestions; nil turns mentions off
    var mentions: MentionController? = nil

    static let font = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> EditorTextView {
        let textView = EditorTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.drawsBackground = false
        textView.textColor = NSColor(hex: 0x18181B)
        textView.insertionPointColor = NSColor(hex: 0x18181B)
        textView.font = Self.font
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 22
        paragraph.maximumLineHeight = 22
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [.font: Self.font, .paragraphStyle: paragraph, .foregroundColor: NSColor(hex: 0x18181B)]
        textView.textContainerInset = NSSize(width: 15, height: 14)
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.placeholder = placeholder
        textView.onEscape = onEscape
        textView.onLayout = { [weak coordinator = context.coordinator] in coordinator?.measure() }
        textView.string = text
        context.coordinator.styleMentions()
        textView.setAccessibilityLabel("Description (Markdown)")
        proxy.textView = textView
        context.coordinator.textView = textView
        return textView
    }

    func updateNSView(_ textView: EditorTextView, context: Context) {
        context.coordinator.parent = self
        proxy.textView = textView
        textView.placeholder = placeholder
        textView.onEscape = onEscape
        // Only push outside changes (e.g. a checklist toggled elsewhere); typing already matches.
        if textView.string != text {
            let selection = textView.selectedRange()
            textView.string = text
            let length = (text as NSString).length
            textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
            context.coordinator.styleMentions()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditor
        weak var textView: EditorTextView?

        init(_ parent: MarkdownEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
            measure()
            styleMentions()
            parent.mentions?.update(from: textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView else { return }
            parent.mentions?.update(from: textView)
        }

        /// While the @ suggestions are open, the arrows, ↩, ⇥ and Esc drive them
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let mentions = parent.mentions, mentions.isActive else { return false }
            switch selector {
            case #selector(NSResponder.moveUp(_:)): mentions.move(-1)
            case #selector(NSResponder.moveDown(_:)): mentions.move(1)
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): mentions.choose()
            case #selector(NSResponder.cancelOperation(_:)): mentions.dismiss()
            default: return false
            }
            return true
        }

        /// Mentions read as `@Name` in color with their long `(flowmate://…)` part faded
        func styleMentions() {
            guard let textView, let layout = textView.layoutManager else { return }
            let ns = textView.string as NSString
            let all = NSRange(location: 0, length: ns.length)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
            guard ns.range(of: "](flowmate://").location != NSNotFound else { return }
            for match in Self.mentionPattern.matches(in: textView.string, range: all) {
                layout.addTemporaryAttribute(.foregroundColor, value: NSColor(hex: 0x6D28D9), forCharacterRange: match.range(at: 1))
                layout.addTemporaryAttribute(.foregroundColor, value: NSColor(hex: 0xC4C4CC), forCharacterRange: match.range(at: 2))
            }
        }

        private static let mentionPattern = try! NSRegularExpression(pattern: #"(\[@[^\]\n]*\])(\(flowmate://[^)\s]*\))"#)

        func textDidBeginEditing(_ notification: Notification) { parent.isFocused = true }
        func textDidEndEditing(_ notification: Notification) { parent.isFocused = false }

        /// Reports the text's height so SwiftUI can resize the editor.
        func measure() {
            guard let textView, textView.bounds.width > 0 else { return }
            let height = textView.contentHeight(forWidth: textView.bounds.width)
            guard abs(height - parent.height) > 0.5 else { return }
            // Not during a SwiftUI update pass
            DispatchQueue.main.async { [parent] in parent.height = height }
        }
    }
}

/// NSTextView with a placeholder, an Esc hook and a content-height measure.
final class EditorTextView: NSTextView {
    var placeholder = ""
    var onEscape: () -> Void = {}
    var onLayout: () -> Void = {}

    /// Height of the laid-out text plus insets at a given width
    func contentHeight(forWidth width: CGFloat) -> CGFloat {
        guard let container = textContainer, let layout = layoutManager else { return 0 }
        let inner = max(10, width - textContainerInset.width * 2)
        if abs(container.size.width - inner) > 0.5 {
            container.size = NSSize(width: inner, height: .greatestFiniteMagnitude)
        }
        layout.ensureLayout(for: container)
        var used = layout.usedRect(for: container).height
        // An empty last line after a newline isn't in usedRect; count it so the caret stays visible
        used = max(used, layout.extraLineFragmentRect.maxY)
        return ceil(used + textContainerInset.height + 18)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { onLayout() }
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let padding = textContainer?.lineFragmentPadding ?? 5
        let rect = NSRect(
            x: textContainerInset.width + padding,
            y: textContainerInset.height,
            width: bounds.width - (textContainerInset.width + padding) * 2,
            height: bounds.height - textContainerInset.height * 2
        )
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 22
        (placeholder as NSString).draw(in: rect, withAttributes: [
            .font: MarkdownEditor.font,
            .foregroundColor: NSColor(hex: 0x6E6E78),
            .paragraphStyle: paragraph,
        ])
    }
}
