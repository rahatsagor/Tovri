import AppKit

/// An immediately editable excerpt at the saved caret. The document owns
/// every committed edit and its undo, including while fonts are resolving.
final class RestoringTextView: NSTextView {
    private weak var tab: EditorTab?
    private var version = 0
    private var offset = 0
    private var insertionStart = 0
    private var insertionEnd = 0
    var openEditor: () -> EditorTextView? = { nil }

    convenience init?(tab: EditorTab, frame: NSRect) {
        let doc = tab.document
        guard let selection = tab.pendingSelection, selection.length == 0,
              !doc.isReadOnly, !doc.isTransient, doc.length > 0, (0...doc.length).contains(selection.location) else { return nil }
        let caret = selection.location
        guard !doc.undoManager.canUndo, !doc.undoManager.canRedo else { return nil }
        if caret < doc.length, doc.string.rangeOfComposedCharacterSequence(at: caret).location != caret { return nil }
        let start = doc.string.rangeOfComposedCharacterSequence(at: max(0, caret - 512)).location
        let end = NSMaxRange(doc.string.rangeOfComposedCharacterSequence(at: min(doc.length - 1, caret + 512)))
        guard end - start < 4096 else { return nil }
        self.init(frame: frame)
        self.tab = tab
        version = doc.editVersion
        offset = start
        insertionStart = caret
        insertionEnd = caret
        isRichText = false
        allowsUndo = false
        isAutomaticTextCompletionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        if #available(macOS 14.0, *) { inlinePredictionType = .no }
        if #available(macOS 15.0, *) { writingToolsBehavior = .none }
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isContinuousSpellCheckingEnabled = false
        backgroundColor = ThemeManager.shared.active.editorBackground
        insertionPointColor = ThemeManager.shared.active.caret
        textContainerInset = NSSize(width: 32, height: 12)
        let excerpt = doc.string.substring(with: NSRange(location: start, length: end - start))
        textStorage?.setAttributedString(NSAttributedString(string: excerpt, attributes: doc.baseAttributes))
        setSelectedRange(NSRange(location: caret - start, length: 0))
    }

    private func documentRange(_ local: NSRange) -> NSRange {
        guard local.location != NSNotFound, local.location <= (string as NSString).length,
              local.length <= (string as NSString).length - local.location,
              tab?.document.editVersion == version else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: local.location + offset, length: local.length)
    }

    override func insertText(_ input: Any, replacementRange: NSRange) {
        guard let tab, superview != nil else { return }
        let doc = tab.document
        let value = (input as? NSAttributedString)?.string ?? (input as? String ?? "")
        guard version == doc.editVersion, doc.editorCount == 0, !doc.isReadOnly,
              replacementRange.location == NSNotFound, !value.isEmpty, value.utf16.count <= 256,
              !value.contains("\r"), !value.contains("\n"),
              selectedRange() == NSRange(location: insertionEnd - offset, length: 0),
              !["(", "[", "{", "'", "\"", "`", "-"].contains(value) else {
            let range = documentRange(replacementRange)
            openEditor()?.insertText(input, replacementRange: range)
            return
        }
        let range = NSRange(location: insertionEnd, length: 0)
        _ = doc.applyReplaceEdits([(range, value)], actionName: "Typing")
        version = doc.editVersion
        textStorage?.replaceCharacters(in: selectedRange(), with: NSAttributedString(string: value, attributes: doc.baseAttributes))
        insertionEnd += value.utf16.count
        tab.pendingSelection = NSRange(location: insertionEnd, length: 0)
        // A user may have scrolled away from the caret before quitting.
        // After typing, follow the edit instead of restoring that old viewport.
        tab.pendingAnchor = .init(index: insertionEnd, offset: CGPoint(x: 0, y: bounds.height / 2))
        setSelectedRange(NSRange(location: insertionEnd - offset, length: 0))
    }

    // Never apply a command such as Select All, Paste, or an IME replacement
    // to a partial document. Finish opening the full editor for those actions.
    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool { false }
    override func doCommand(by selector: Selector) { openEditor()?.doCommand(by: selector) }
    override func selectAll(_ sender: Any?) { openEditor()?.selectAll(sender) }
    override func cut(_ sender: Any?) { openEditor()?.cut(sender) }
    override func copy(_ sender: Any?) { openEditor()?.copy(sender) }
    override func paste(_ sender: Any?) { openEditor()?.paste(sender) }
    override func mouseDown(with event: NSEvent) { _ = openEditor() }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let range = documentRange(replacementRange)
        openEditor()?.setMarkedText(string, selectedRange: selectedRange, replacementRange: range)
    }

    var insertedRange: NSRange? {
        guard let tab, version == tab.document.editVersion, insertionEnd > insertionStart else { return nil }
        return NSRange(location: insertionStart, length: insertionEnd - insertionStart)
    }
}
