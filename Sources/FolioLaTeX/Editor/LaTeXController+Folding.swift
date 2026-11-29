import AppKit
import FolioCode

/// Folding sections and environments, and the notes drawn in the text (problem messages,
/// "N lines" badges on folds).
///
/// A fold hides its characters by giving them null glyphs and zero-width line breaks
/// (layout manager delegate), so the text itself never changes: undo, saving, search and
/// SyncTeX all see the real document.
extension LaTeXController: @preconcurrency NSLayoutManagerDelegate {
    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>, font: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        do {
            guard !folded.isEmpty else { return 0 }
            let count = glyphRange.length
            var changed = false
            var modified = [NSLayoutManager.GlyphProperty](unsafeUninitializedCapacity: count) { buffer, initialized in
                for i in 0..<count {
                    let hidden = folded.contains { NSLocationInRange(characterIndexes[i], $0) }
                    buffer[i] = hidden ? .null : properties[i]
                    if hidden { changed = true }
                }
                initialized = count
            }
            guard changed else { return 0 }
            modified.withUnsafeMutableBufferPointer { buffer in
                layoutManager.setGlyphs(
                    glyphs, properties: buffer.baseAddress!, characterIndexes: characterIndexes, font: font, forGlyphRange: glyphRange)
            }
            return count
        }
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction, forControlCharacterAt charIndex: Int
    ) -> NSLayoutManager.ControlCharacterAction {
        folded.contains { NSLocationInRange(charIndex, $0) } ? .zeroAdvancement : action
    }

    // MARK: Folds

    /// The hidden characters for a fold of lines `start...end`: from the end of the first
    /// line through the end of the last, so the first line stays and the last line's newline
    /// ends it.
    func hiddenRange(startLine: Int, endLine: Int) -> NSRange? {
        guard let textView, endLine > startLine, endLine < highlighter.lines.count else { return nil }
        let length = textView.text.length
        let from = highlighter.lines.contentRange(ofLine: startLine, length: length).upperBound
        let to = highlighter.lines.contentRange(ofLine: endLine, length: length).upperBound
        return to > from ? NSRange(location: from, length: to - from) : nil
    }

    /// Fold toggles for the gutter: start line → whether it's folded now.
    var foldStarts: [Int: Bool] {
        var out: [Int: Bool] = [:]
        for fold in structure.folds where out[fold.startLine] == nil { out[fold.startLine] = false }
        guard let textView else { return out }
        let length = textView.text.length
        for range in folded where range.location <= length {
            out[highlighter.lines.line(containing: range.location)] = true
        }
        return out
    }

    func toggleFold(atLine line: Int) {
        guard let textView else { return }
        if let index = folded.firstIndex(where: { highlighter.lines.line(containing: $0.location) == line }) {
            folded.remove(at: index)
        } else if let fold = structure.folds.filter({ $0.startLine == line }).max(by: { $0.endLine < $1.endLine }),
            let range = hiddenRange(startLine: fold.startLine, endLine: fold.endLine)
        {
            folded.removeAll { NSIntersectionRange($0, range).length > 0 }
            folded.append(range)
            // Keep the caret visible.
            if NSLocationInRange(textView.selectedRange().location, range) {
                textView.setSelectedRange(NSRange(location: range.location, length: 0))
            }
        }
        refreshFolds()
    }

    /// Fold every section (⌥⌘0-style "fold all") or unfold everything.
    func foldAll(_ fold: Bool) {
        folded = []
        if fold {
            for f in structure.folds where structure.sections.contains(where: { $0.line == f.startLine }) {
                if let range = hiddenRange(startLine: f.startLine, endLine: f.endLine),
                    !folded.contains(where: { NSIntersectionRange($0, range).length > 0 })
                {
                    folded.append(range)
                }
            }
        }
        refreshFolds()
    }

    func unfold(containing location: Int) {
        let before = folded.count
        folded.removeAll { NSLocationInRange(location, $0) && location != $0.location }
        if folded.count != before { refreshFolds() }
    }

    func refreshFolds() {
        guard let textView, let layoutManager = textView.layoutManager else { return }
        let all = NSRange(location: 0, length: textView.text.length)
        layoutManager.invalidateGlyphs(forCharacterRange: all, changeInLength: 0, actualCharacterRange: nil)
        layoutManager.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
        textView.needsDisplay = true
        ruler?.needsDisplay = true
        colorizeVisible()
    }

    func handleFoldBadgeClick(at point: NSPoint) -> Bool {
        guard let badge = foldBadges.first(where: { $0.rect.contains(point) }) else { return false }
        folded.removeAll { $0 == badge.range }
        refreshFolds()
        return true
    }

    // MARK: Annotations

    /// Draws problem notes at the end of their lines and badges on folds.
    func drawAnnotations(in dirtyRect: NSRect) {
        guard let textView, let layoutManager = textView.layoutManager else { return }
        let text = textView.text
        let origin = textView.textContainerOrigin
        let noteFont = NSFont.systemFont(ofSize: max(10, CGFloat(fontSize) - 2))
        foldBadges = []

        func lastFragment(endingAt location: Int) -> NSRect? {
            guard location <= text.length, text.length > 0 else { return nil }
            let glyph = layoutManager.glyphIndexForCharacter(at: max(0, min(location, text.length) - (location == text.length ? 1 : 0)))
            var rect = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
            rect = rect.offsetBy(dx: origin.x, dy: origin.y)
            return rect
        }

        // Fold badges: "⋯ 12 lines" right after the folded line's text.
        for range in folded where range.upperBound <= text.length {
            guard let rect = lastFragment(endingAt: range.location), rect.intersects(dirtyRect.insetBy(dx: 0, dy: -40)) else { continue }
            let hiddenLines = text.substring(with: range).filter { $0 == "\n" }.count
            let label = "\(hiddenLines) \(hiddenLines == 1 ? "line" : "lines")" as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: noteFont, .foregroundColor: CodeTheme.muted]
            let size = label.size(withAttributes: attributes)
            let badge = NSRect(x: rect.maxX + 8, y: rect.midY - size.height / 2 - 1, width: size.width + 16, height: size.height + 2)
            let path = NSBezierPath(roundedRect: badge, xRadius: badge.height / 2, yRadius: badge.height / 2)
            CodeTheme.currentLine.setFill()
            path.fill()
            CodeTheme.muted.withAlphaComponent(0.35).setStroke()
            path.lineWidth = 0.5
            path.stroke()
            label.draw(at: NSPoint(x: badge.minX + 8, y: badge.minY + 1), withAttributes: attributes)
            foldBadges.append((badge, range))
        }

        // Problem notes, right-aligned when they fit after the line's text.
        var seenLines = Set<Int>()
        for d in fileDiagnostics where d.severity != .badbox {
            guard let line = d.line, line - 1 < highlighter.lines.count, seenLines.insert(line).inserted else { continue }
            let content = highlighter.lines.contentRange(ofLine: line - 1, length: text.length)
            guard !folded.contains(where: { NSLocationInRange(content.location, $0) }) else { continue }
            guard let rect = lastFragment(endingAt: content.upperBound), rect.intersects(dirtyRect.insetBy(dx: 0, dy: -40)) else {
                continue
            }
            let available = textView.bounds.width - rect.maxX - 40
            guard available > 120 else { continue }
            let color = LaTeXTheme.color(d.severity)
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [.font: noteFont, .foregroundColor: color, .paragraphStyle: style]
            let message = d.message as NSString
            let size = message.size(withAttributes: attributes)
            let width = min(size.width, available - 16)
            let x = textView.bounds.width - width - 20
            let box = NSRect(x: x - 8, y: rect.midY - size.height / 2 - 1, width: width + 16, height: size.height + 2)
            let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
            color.withAlphaComponent(0.09).setFill()
            path.fill()
            message.draw(
                with: NSRect(x: x, y: box.minY + 1, width: width, height: size.height),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
        }
    }
}
