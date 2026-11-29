import AppKit
import FolioCode

/// Colors only what's on screen, the way FolioCode's `SyntaxHighlighter` does: temporary
/// attributes (no undo, no relayout), a per-line lexer-state cache invalidated from the edited
/// line down, and lines over ``maxLineLength`` left plain. A 100-page thesis colors a screenful
/// in well under a millisecond.
final class TeXHighlighter {
    private(set) var lines = LineIndex()
    private var states: [TeXLexState] = [.initial]
    private var valid = 1
    private var buffer = [UInt16](repeating: 0, count: 1024)
    private var noTokens: [TeXToken]?

    static let maxLineLength = 20_000

    static let colors: [TeXTokenKind: NSColor] = [
        .command: CodeTheme.color(SyntaxPalette.keyword),
        .heading: CodeTheme.color(SyntaxPalette.type),
        .environment: CodeTheme.color(SyntaxPalette.type),
        .key: CodeTheme.color(SyntaxPalette.number),
        .math: CodeTheme.color(SyntaxPalette.string),
        .comment: CodeTheme.muted,
        .brace: CodeTheme.muted,
        .special: CodeTheme.color(SyntaxPalette.keyword),
        .verbatim: CodeTheme.color(SyntaxPalette.string),
    ]

    func reset(text: NSString) {
        lines = LineIndex(text)
        states = Array(repeating: .initial, count: lines.count)
        valid = 1
    }

    func didEdit(_ text: NSString, editedRange: NSRange, delta: Int) {
        let (first, removed, inserted) = lines.apply(editedRange: editedRange, delta: delta, in: text)
        states.replaceSubrange(first + 1..<first + 1 + removed, with: repeatElement(TeXLexState.initial, count: inserted))
        valid = min(valid, first + 1)
    }

    /// The state at the start of `line`.
    func state(atLine line: Int, in text: NSString) -> TeXLexState {
        guard line < lines.count else { return .initial }
        catchUp(through: line, in: text)
        return states[line]
    }

    func tokens(forLine line: Int, in text: NSString) -> [TeXToken] {
        guard line < lines.count else { return [] }
        catchUp(through: line, in: text)
        var tokens: [TeXToken]? = []
        _ = withLine(line, in: text) { TeXLexer.lex($0, state: states[line], tokens: &tokens) }
        return tokens ?? []
    }

    /// Prose ranges of a line (absolute offsets), for spell check.
    func prose(forLine line: Int, in text: NSString) -> [NSRange] {
        guard line < lines.count else { return [] }
        catchUp(through: line, in: text)
        let start = lines.start(ofLine: line)
        return withLine(line, in: text) { TeXText.proseRanges($0, state: states[line]).ranges }?
            .map { NSRange(location: $0.location + start, length: $0.length) } ?? []
    }

    func colorize(_ range: NSRange, in text: NSString, layoutManager: NSLayoutManager) {
        guard text.length > 0 else { return }
        let first = lines.line(containing: range.location)
        let last = lines.line(containing: min(range.upperBound, text.length))
        let start = lines.start(ofLine: first)
        let end = last + 1 < lines.count ? lines.start(ofLine: last + 1) : text.length
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: start, length: end - start))
        for line in first...last {
            let lineStart = lines.start(ofLine: line)
            for token in tokens(forLine: line, in: text) {
                guard let color = Self.colors[token.kind] else { continue }
                layoutManager.addTemporaryAttribute(
                    .foregroundColor, value: color,
                    forCharacterRange: NSRange(location: lineStart + token.start, length: token.end - token.start))
            }
        }
    }

    private func catchUp(through line: Int, in text: NSString) {
        while valid <= line, valid < lines.count {
            states[valid] =
                withLine(valid - 1, in: text) { TeXLexer.lex($0, state: states[valid - 1], tokens: &noTokens) } ?? states[valid - 1]
            valid += 1
        }
    }

    private func withLine<R>(_ line: Int, in text: NSString, _ body: (UnsafeBufferPointer<UInt16>) -> R) -> R? {
        let range = lines.contentRange(ofLine: line, length: text.length)
        guard range.length <= Self.maxLineLength, range.upperBound <= text.length else { return nil }
        if buffer.count < range.length { buffer = [UInt16](repeating: 0, count: range.length) }
        return buffer.withUnsafeMutableBufferPointer { b -> R? in
            guard let base = b.baseAddress else { return nil }
            text.getCharacters(base, range: range)
            return body(UnsafeBufferPointer(start: base, count: range.length))
        }
    }

    /// The math span around `location` (for hover preview): the whole `$…$`, `\[…\]` or
    /// math environment body, without its delimiters. Spans up to 40 lines.
    func mathSpan(at location: Int, in text: NSString) -> NSRange? {
        guard location < text.length else { return nil }
        let line = lines.line(containing: location)
        let lineStart = lines.start(ofLine: line)
        let offset = location - lineStart
        let tokens = tokens(forLine: line, in: text)
        guard tokens.contains(where: { $0.kind == .math && $0.start <= offset && offset < $0.end }) else { return nil }
        // Walk back to where math starts and forward to where it ends, by lexer state.
        var startLine = line
        while startLine > 0, state(atLine: startLine, in: text).math != .none, line - startLine < 40 { startLine -= 1 }
        var endLine = line
        while endLine + 1 < lines.count, state(atLine: endLine + 1, in: text).math != .none, endLine - line < 40 { endLine += 1 }
        // Collect contiguous math tokens around the location across those lines.
        var pieces: [NSRange] = []
        for l in startLine...endLine {
            let base = lines.start(ofLine: l)
            for t in self.tokens(forLine: l, in: text) where t.kind == .math {
                pieces.append(NSRange(location: base + t.start, length: t.end - t.start))
            }
        }
        // Merge pieces separated only by whitespace, and keep the run containing `location`.
        var runs: [NSRange] = []
        for piece in pieces {
            if let last = runs.last {
                let gap = NSRange(location: last.upperBound, length: max(0, piece.location - last.upperBound))
                if piece.location >= last.upperBound, text.substring(with: gap).allSatisfy(\.isWhitespace) {
                    runs[runs.count - 1] = NSRange(location: last.location, length: piece.upperBound - last.location)
                    continue
                }
            }
            runs.append(piece)
        }
        guard var run = runs.first(where: { NSLocationInRange(location, $0) || $0.upperBound == location }) else { return nil }
        // Trim delimiters.
        var body = text.substring(with: run)
        for (open, close) in [("$$", "$$"), ("\\[", "\\]"), ("\\(", "\\)"), ("$", "$")] where body.hasPrefix(open) {
            body.removeFirst(open.count)
            run.location += (open as NSString).length
            run.length -= (open as NSString).length
            if body.hasSuffix(close) { run.length -= (close as NSString).length }
            break
        }
        return run.length > 0 ? run : nil
    }
}
