import AppKit
import FolioCode
import SwiftUI

/// Completion, snippets, folding, hover previews and the editing commands.
extension LaTeXController {
    struct Completion: Equatable {
        var context: TeXCompletion.Context
        var items: [TeXCompletion.Item]
        var selected = 0
    }

    // MARK: Completion

    func didType(_ typed: String) {
        // Typing invalidates the hover preview and moves through placeholders.
        dismissHover()
        updateCompletion(explicit: false)
    }

    func completionSources(caret: Int) -> TeXCompletion.Sources {
        var sources = TeXCompletion.Sources()
        sources.structure = structure
        sources.projectLabels = project?.labels ?? []
        sources.projectCommands = project?.commands ?? []
        sources.bibliography = project?.bibliography ?? []
        sources.files = project?.paths ?? []
        if let textView {
            let line = highlighter.lines.line(containing: caret)
            let offset = caret - highlighter.lines.start(ofLine: line)
            let tokens = highlighter.tokens(forLine: line, in: textView.text)
            sources.inMath =
                tokens.contains { $0.kind == .math && $0.start < offset && offset <= $0.end }
                || highlighter.state(atLine: line, in: textView.text).math != .none
        }
        // The innermost environment still open at the caret, for \end{.
        sources.openEnvironment =
            structure.blocks.filter { $0.begin < caret && $0.end >= caret }.max { $0.begin < $1.begin }?.name
            ?? structure.unmatched.last { $0.isBegin && highlighter.lines.start(ofLine: $0.line) < caret }?.name
        return sources
    }

    func updateCompletion(explicit: Bool) {
        guard let textView else { return }
        let caret = textView.selectedRange().location
        guard textView.selectedRange().length == 0, let context = TeXCompletion.context(in: textView.text, caret: caret) else {
            _ = dismissCompletion()
            return
        }
        // Commands open after one letter (or on ⌃Space); keys open right after the brace.
        if !explicit, context.kind == .command, context.prefix.isEmpty {
            _ = dismissCompletion()
            return
        }
        let items = TeXCompletion.items(for: context, sources: completionSources(caret: caret))
        guard !items.isEmpty,
            !(items.count == 1 && items[0].label.hasSuffix(context.prefix)
                && items[0].label.count == context.prefix.count + (context.kind == .command ? 1 : 0) && !explicit)
        else {
            _ = dismissCompletion()
            return
        }
        let previous = completion?.items[safe: completion?.selected ?? 0]?.id
        completion = Completion(context: context, items: items, selected: items.firstIndex { $0.id == previous } ?? 0)
        showCompletionPanel()
    }

    func moveCompletion(by delta: Int) -> Bool {
        guard var completion, !completion.items.isEmpty else { return false }
        completion.selected = (completion.selected + delta + completion.items.count) % completion.items.count
        self.completion = completion
        announceCompletionItem()
        return true
    }

    func dismissCompletion() -> Bool {
        guard completion != nil else { return false }
        completion = nil
        completionPanel?.orderOut(nil)
        return true
    }

    @discardableResult
    func acceptCompletion(index: Int? = nil) -> Bool {
        guard let completion, let textView, let item = completion.items[safe: index ?? completion.selected] else { return false }
        _ = dismissCompletion()
        let context = completion.context
        var range = context.range
        let text = textView.text
        let closerFollows = range.upperBound < text.length && text.character(at: range.upperBound) == 125
        // Environment snippets bring their own `}`: swallow the one the editor auto-paired.
        if context.kind == .environment, closerFollows { range.length += 1 }
        insertSnippet(item.insert, replacing: range, action: "Complete \(item.label)")
        if context.kind == .label || context.kind == .file, closerFollows {
            textView.setSelectedRange(NSRange(location: textView.selectedRange().location + 1, length: 0))
        }
        // \ref and \cite: open the key list right away.
        if item.kind == .command, item.insert.contains("ref{") || item.insert.contains("cite{") { updateCompletion(explicit: true) }
        return true
    }

    /// Inserts snippet text, selects the first placeholder and remembers the rest for Tab.
    func insertSnippet(_ snippet: String, replacing range: NSRange, action: String) {
        guard let textView else { return }
        let expanded = TeXCatalog.expand(snippet)
        textView.replace(
            range, with: expanded.text,
            selection: NSRange(location: range.location + expanded.selection.location, length: expanded.selection.length),
            action: action)
        placeholders = expanded.stops.dropFirst().map { NSRange(location: $0.location + range.location, length: $0.length) }
    }

    func nextPlaceholder() -> Bool {
        guard let textView, !placeholders.isEmpty else { return false }
        let next = placeholders.removeFirst()
        guard next.upperBound <= textView.text.length else {
            placeholders = []
            return false
        }
        textView.setSelectedRange(next)
        return true
    }

    /// Keeps placeholders, folds and hover pointing at the same text after an edit.
    func shiftRanges(editedRange: NSRange, delta: Int) {
        let oldEnd = editedRange.location + editedRange.length - delta
        func shift(_ r: NSRange) -> NSRange? {
            if r.location >= oldEnd { return NSRange(location: r.location + delta, length: r.length) }
            if r.upperBound <= editedRange.location { return r }
            return nil
        }
        placeholders = placeholders.compactMap(shift)
        let before = folded.count
        folded = folded.compactMap(shift)
        if folded.count != before { refreshFolds() }
    }

    private func announceCompletionItem() {
        guard let completion, let item = completion.items[safe: completion.selected] else { return }
        NSAccessibility.post(
            element: textView as Any, notification: .announcementRequested,
            userInfo: [.announcement: "\(item.label), \(item.detail)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func showCompletionPanel() {
        guard let textView, let window = textView.window, let completion else { return }
        let panel = completionPanel ?? CompletionPanel(controller: self)
        completionPanel = panel
        let caretRect = textView.firstRect(
            forCharacterRange: NSRange(location: completion.context.range.location, length: 0), actualRange: nil)
        let size = panel.preferredSize(rows: completion.items.count)
        var origin = NSPoint(x: caretRect.minX - 8, y: caretRect.minY - size.height - 4)
        if let screen = window.screen?.visibleFrame, origin.y < screen.minY { origin.y = caretRect.maxY + 4 }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
        if completion.items.count > 0 { announceCompletionItem() }
    }

    // MARK: Brackets

    func updateBracketMatch() {
        guard let textView, let layoutManager = textView.layoutManager else { return }
        for range in bracketRanges where range.upperBound <= textView.text.length {
            layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
        }
        bracketRanges = []
        let selection = textView.selectedRange()
        guard selection.length == 0 else { return }
        let text = textView.text
        // \begin{…}/\end{…}: highlight both commands.
        let lineRange = text.lineRange(for: NSRange(location: selection.location, length: 0))
        let nsLine = text.substring(with: lineRange) as NSString
        let offset = selection.location - lineRange.location
        for keyword in ["\\begin{", "\\end{"] {
            var search = NSRange(location: 0, length: nsLine.length)
            while true {
                let found = nsLine.range(of: keyword, options: [], range: search)
                guard found.location != NSNotFound else { break }
                let close = nsLine.range(
                    of: "}", options: [], range: NSRange(location: found.upperBound, length: nsLine.length - found.upperBound))
                let end = close.location == NSNotFound ? found.upperBound : close.upperBound
                if offset >= found.location, offset <= end {
                    let absolute = lineRange.location + found.location
                    if let partner = structure.partner(of: absolute) {
                        let partnerLine = text.lineRange(for: NSRange(location: partner, length: 0))
                        let partnerClose = text.range(
                            of: "}", options: [], range: NSRange(location: partner, length: partnerLine.upperBound - partner))
                        bracketRanges = [
                            NSRange(location: absolute, length: end - found.location),
                            NSRange(
                                location: partner,
                                length: (partnerClose.location == NSNotFound ? partner + 5 : partnerClose.upperBound) - partner),
                        ]
                    }
                }
                search = NSRange(location: found.upperBound, length: nsLine.length - found.upperBound)
            }
        }
        if bracketRanges.isEmpty {
            for index in [selection.location - 1, selection.location] {
                if let match = Self.matchingBrace(in: text, at: index) {
                    bracketRanges = [NSRange(location: index, length: 1), NSRange(location: match, length: 1)]
                    break
                }
            }
        }
        for range in bracketRanges where range.upperBound <= text.length {
            layoutManager.addTemporaryAttribute(.backgroundColor, value: CodeTheme.bracket, forCharacterRange: range)
        }
    }

    /// The partner of the `{ } [ ]` at `index`, skipping escaped braces. Looks 50 000 characters.
    static func matchingBrace(in s: NSString, at index: Int) -> Int? {
        guard index >= 0, index < s.length else { return nil }
        let c = s.character(at: index)
        let pairs: [UInt16: (UInt16, Int)] = [123: (125, 1), 91: (93, 1), 125: (123, -1), 93: (91, -1)]
        guard let (partner, step) = pairs[c], index == 0 || s.character(at: index - 1) != 92 else { return nil }
        var depth = 0
        var i = index
        var budget = 50_000
        while i >= 0, i < s.length, budget > 0 {
            let ch = s.character(at: i)
            let escaped = i > 0 && s.character(at: i - 1) == 92
            if !escaped {
                if ch == c { depth += 1 }
                if ch == partner {
                    depth -= 1
                    if depth == 0 { return i }
                }
            }
            i += step
            budget -= 1
        }
        return nil
    }

    // MARK: Commands

    func wrapSelection(command: String) {
        guard let textView else { return }
        let selection = textView.selectedRange()
        let selected = textView.text.substring(with: selection)
        let open = "\\\(command){"
        textView.replace(
            selection, with: open + selected + "}",
            selection: NSRange(location: selection.location + (open as NSString).length, length: (selected as NSString).length),
            action: command == "textbf" ? "Bold" : command == "textit" ? "Italic" : "Format")
    }

    func toggleComment() {
        guard let textView else { return }
        let text = textView.text
        let block = text.lineRange(for: textView.selectedRange())
        let lines = text.substring(with: block).components(separatedBy: "\n")
        let content = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let commented = !content.isEmpty && content.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("%") }
        let updated = lines.enumerated().map { index, line -> String in
            if line.isEmpty && index == lines.count - 1 { return line }
            if commented, let range = line.range(of: "%") {
                var out = line
                out.removeSubrange(range)
                if out[range.lowerBound...].hasPrefix(" ") { out.remove(at: range.lowerBound) }
                return out
            }
            return line.trimmingCharacters(in: .whitespaces).isEmpty ? line : "% " + line
        }.joined(separator: "\n")
        textView.replace(
            block, with: updated, selection: NSRange(location: block.location, length: (updated as NSString).length),
            action: commented ? "Uncomment" : "Comment")
    }

    /// Inserts LaTeX at the caret (equation editor, table builder, palette).
    func insert(_ latex: String, action: String) {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
        textView.replace(textView.selectedRange(), with: latex, action: action)
    }

    func applyTemplate(_ template: TeXTemplate) {
        guard let textView else { return }
        textView.replace(
            NSRange(location: 0, length: textView.text.length), with: template.source, selection: NSRange(location: 0, length: 0),
            action: "Use \(template.title) Template")
        scheduleParse(immediately: true)
    }

    /// The math the caret is in, for the equation editor's "Edit" and the keyboard preview.
    var mathAtCaret: (range: NSRange, latex: String)? {
        guard let textView,
            let range = highlighter.mathSpan(at: max(0, textView.selectedRange().location - 1), in: textView.text)
                ?? highlighter.mathSpan(at: textView.selectedRange().location, in: textView.text)
        else { return nil }
        return (range, textView.text.substring(with: range))
    }

    // MARK: Hover preview

    func hover(at index: Int?, point: NSPoint) {
        hoverTask?.cancel()
        guard let index, let textView, let span = highlighter.mathSpan(at: index, in: textView.text) else {
            if let hoverRange, let index, NSLocationInRange(index, hoverRange) { return }
            dismissHover()
            return
        }
        if span == hoverRange, hoverPopover?.isShown == true { return }
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.showMathPreview(span)
        }
    }

    /// Shows a rendered preview of the math in `span` (also bound to a key, for keyboard users).
    func showMathPreview(_ span: NSRange? = nil) {
        guard let textView, let span = span ?? mathAtCaret?.range else { return }
        let latex = textView.text.substring(with: span)
        guard latex.trimmingCharacters(in: .whitespacesAndNewlines).count > 0, latex.count < 4000 else { return }
        dismissHover()
        var options = MathRender.Options()
        options.fontSize = CGFloat(fontSize) * 1.6
        options.color = CodeTheme.foreground
        options.padding = 0
        let image = MathRender.image(latex, options: options)
        let controller = NSHostingController(rootView: MathPreviewBubble(image: image, latex: latex))
        controller.sizingOptions = .preferredContentSize
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .semitransient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
        let glyphs = layoutManager.glyphRange(forCharacterRange: span, actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
        rect = rect.offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        // Anchor to the first line of the span so the bubble doesn't cover what you're reading.
        let first = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        rect = NSRect(
            x: rect.minX, y: first.minY + textView.textContainerOrigin.y, width: max(8, min(rect.width, 400)), height: first.height)
        popover.show(relativeTo: rect, of: textView, preferredEdge: .maxY)
        hoverPopover = popover
        hoverRange = span
    }

    func dismissHover() {
        hoverTask?.cancel()
        hoverPopover?.performClose(nil)
        hoverPopover = nil
        hoverRange = nil
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// The hover bubble: the rendered formula on the page color, with its source for VoiceOver.
struct MathPreviewBubble: View {
    let image: NSImage
    let latex: String

    var body: some View {
        Image(nsImage: image)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .accessibilityLabel(image.accessibilityDescription ?? "Equation")
            .accessibilityHint(latex)
    }
}
