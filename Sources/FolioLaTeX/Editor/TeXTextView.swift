import AppKit
import FolioCode

/// The LaTeX source surface. Typing helpers (brace and `$` pairs, `\begin` closes itself on
/// Return), the completion list's keys, hover for math preview, and inline problem notes.
/// Every edit goes through ``replace(_:with:selection:action:)`` so it's one undo step.
final class TeXTextView: NSTextView {
    weak var controller: LaTeXController?
    var indentUnit = "  "

    var text: NSString { textStorage?.mutableString ?? "" }

    // MARK: Edits

    func replace(_ range: NSRange, with string: String, selection: NSRange? = nil, action: String? = nil) {
        if action != nil { breakUndoCoalescing() }
        guard shouldChangeText(in: range, replacementString: string) else { return }
        textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: string, attributes: typingAttributes))
        didChangeText()
        let caret = selection ?? NSRange(location: range.location + (string as NSString).length, length: 0)
        setSelectedRange(caret)
        scrollRangeToVisible(caret)
        if let action {
            undoManager?.setActionName(action)
            breakUndoCoalescing()
        }
    }

    private var single: Bool { selectedRanges.count == 1 && !hasMarkedText() }

    private func character(at index: Int) -> UInt16? { index >= 0 && index < text.length ? text.character(at: index) : nil }

    // MARK: Typing

    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard replacementRange.location == NSNotFound, single, let typed = string as? String, isEditable else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        let selection = selectedRange()
        let next = character(at: selection.location)
        let previous = character(at: selection.location - 1)
        let escaped = previous == 92  // \
        let closers: Set<String> = ["}", "]", ")"]
        if selection.length == 0, (closers.contains(typed) || (typed == "$" && !escaped)), next == typed.utf16.first {
            // Type over the closer we inserted.
            setSelectedRange(NSRange(location: selection.location + 1, length: 0))
        } else if (typed == "{" || typed == "$"), !escaped,
            selection.length > 0 || next == nil || [10, 32, 125, 93, 41, 44, 46].contains(next!)
        {
            // Wrap a selection, or pair when the next character is a boundary.
            let close = typed == "{" ? "}" : "$"
            let selected = text.substring(with: selection)
            replace(
                selection, with: typed + selected + close,
                selection: NSRange(location: selection.location + 1, length: (selected as NSString).length))
        } else {
            super.insertText(string, replacementRange: replacementRange)
        }
        controller?.didType(typed)
    }

    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        if single, selection.length == 0, let before = character(at: selection.location - 1), let after = character(at: selection.location),
            (before == 123 && after == 125) || (before == 36 && after == 36), character(at: selection.location - 2) != 92
        {
            replace(NSRange(location: selection.location - 1, length: 2), with: "")
            controller?.didType("")
            return
        }
        super.deleteBackward(sender)
        controller?.didType("")
    }

    override func insertNewline(_ sender: Any?) {
        if controller?.acceptCompletion() == true { return }
        guard single, isEditable else { return super.insertNewline(sender) }
        let selection = selectedRange()
        let lineRange = text.lineRange(for: NSRange(location: selection.location, length: 0))
        let line = text.substring(with: NSRange(location: lineRange.location, length: selection.location - lineRange.location))
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        // `\begin{env}` at the end of the line, with no `\end{env}` coming: close it.
        if let env = Self.openedEnvironment(line), !closes(env, after: selection.location) {
            let inner = indent + (env == "document" ? "" : indentUnit)
            let insert = "\n" + inner + "\n" + indent + "\\end{\(env)}"
            replace(selection, with: insert, selection: NSRange(location: selection.location + 1 + (inner as NSString).length, length: 0))
            return
        }
        // Continue a list with \item.
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\\item") {
            if trimmed == "\\item" {
                // An empty item ends the list's run of items: remove it.
                replace(NSRange(location: lineRange.location, length: selection.location - lineRange.location), with: indent)
                return
            }
            replace(selection, with: "\n" + indent + "\\item ")
            return
        }
        replace(selection, with: "\n" + indent)
    }

    static func openedEnvironment(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let range = trimmed.range(of: #"\\begin\{([^}]+)\}(\[[^\]]*\])?(\{[^}]*\})*$"#, options: .regularExpression) else {
            return nil
        }
        let match = trimmed[range]
        guard let open = match.firstIndex(of: "{"), let close = match.firstIndex(of: "}") else { return nil }
        return String(match[match.index(after: open)..<close])
    }

    /// Is there an unmatched `\end{env}` soon after `location`? (Looks 4 000 characters ahead.)
    private func closes(_ env: String, after location: Int) -> Bool {
        let window = NSRange(location: location, length: min(4000, text.length - location))
        let ahead = text.substring(with: window)
        let begins = ahead.components(separatedBy: "\\begin{\(env)}").count - 1
        let ends = ahead.components(separatedBy: "\\end{\(env)}").count - 1
        return ends > begins
    }

    override func insertTab(_ sender: Any?) {
        if controller?.acceptCompletion() == true { return }
        if controller?.nextPlaceholder() == true { return }
        guard single, isEditable else { return super.insertTab(sender) }
        replace(selectedRange(), with: indentUnit)
    }

    override func moveUp(_ sender: Any?) {
        if controller?.moveCompletion(by: -1) == true { return }
        super.moveUp(sender)
    }

    override func moveDown(_ sender: Any?) {
        if controller?.moveCompletion(by: 1) == true { return }
        super.moveDown(sender)
    }

    override func cancelOperation(_ sender: Any?) {
        if controller?.dismissCompletion() == true { return }
        super.cancelOperation(sender)
    }

    override func complete(_ sender: Any?) {
        // ⌥⎋ / F5: open completion explicitly.
        controller?.updateCompletion(explicit: true)
    }

    // MARK: Shortcuts that work without the menu

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let controller else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers ?? ""
        switch (flags, key) {
        case ([.command], "b"): controller.wrapSelection(command: "textbf")
        case ([.command], "i"): controller.wrapSelection(command: "textit")
        case ([.command], "/"): controller.toggleComment()
        case ([.command], "\r"): controller.compile()
        case ([.command, .shift], "j"), ([.command, .shift], "J"): controller.showInPDF()
        case ([.control], " "): controller.updateCompletion(explicit: true)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    // MARK: Hover

    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        controller?.hover(at: characterIndexForInsertion(at: point), point: point)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        controller?.hover(at: nil, point: .zero)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let controller, controller.handleFoldBadgeClick(at: point) { return }
        // ⌘-click: show this place in the PDF.
        if event.modifierFlags.contains(.command) {
            super.mouseDown(with: event)
            controller?.showInPDF()
            return
        }
        super.mouseDown(with: event)
    }

    // MARK: Drawing

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard window?.firstResponder === self || window == nil, let lineRect = currentLineRect(), lineRect.intersects(rect) else { return }
        CodeTheme.currentLine.setFill()
        lineRect.fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        controller?.drawAnnotations(in: dirtyRect)
    }

    func currentLineRect() -> NSRect? {
        guard selectedRanges.count == 1, selectedRange().length == 0, let layoutManager, let textStorage else { return nil }
        let location = selectedRange().location
        var rect: NSRect
        if location >= textStorage.length, !layoutManager.extraLineFragmentRect.isEmpty {
            rect = layoutManager.extraLineFragmentRect
        } else {
            let glyph = layoutManager.glyphIndexForCharacter(at: min(location, max(0, textStorage.length - 1)))
            rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        rect.origin.x = 0
        rect.size.width = bounds.width
        rect.origin.y += textContainerOrigin.y
        return rect
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, window.firstResponder === window || window.firstResponder == nil else { return }
            window.makeFirstResponder(self)
        }
    }
}
