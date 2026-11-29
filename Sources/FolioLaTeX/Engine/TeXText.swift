public import Foundation

/// The prose inside LaTeX source: what spell check reads and what word count counts.
/// Commands, math, comments, labels, keys and verbatim are not prose; heading titles are.
public nonisolated enum TeXText {
    /// Prose ranges of one line, relative to the line start.
    public static func proseRanges(_ line: UnsafeBufferPointer<UInt16>, state: TeXLexState) -> (ranges: [NSRange], state: TeXLexState) {
        var tokens: [TeXToken]? = []
        let next = TeXLexer.lex(line, state: state, tokens: &tokens)
        var ranges: [NSRange] = []
        var cursor = 0
        func gap(to end: Int) {
            if end > cursor { ranges.append(NSRange(location: cursor, length: end - cursor)) }
        }
        var previous: TeXTokenKind?
        for token in tokens ?? [] {
            defer { previous = token.kind }
            guard token.end > cursor else { continue }
            switch token.kind {
            case .heading:
                // `\section{Title}`: the title is prose, the command isn't.
                gap(to: token.start)
                var open = token.start
                while open < token.end, line[open] != 123 { open += 1 }
                if open + 1 < token.end { ranges.append(NSRange(location: open + 1, length: max(0, token.end - open - 2))) }
                cursor = token.end
            case .brace where line[token.end - 1] == 91 || (line[token.end - 1] == 123 && previous == .environment):
                // `[opt]` after a command, or `{lrr}` after `\begin{tabular}`: options, not prose.
                gap(to: token.start)
                let closer: UInt16 = line[token.end - 1] == 91 ? 93 : 125
                var close = token.end
                while close < line.count, line[close] != closer { close += 1 }
                cursor = max(cursor, min(line.count, close + 1))
            default:
                gap(to: max(cursor, token.start))
                cursor = max(cursor, token.end)
            }
        }
        gap(to: line.count)
        return (ranges, next)
    }

    /// Words in the document body (between `\begin{document}` and `\end{document}` when present).
    public static func wordCount(_ text: String) -> Int {
        let ns = text as NSString
        var start = 0
        var end = ns.length
        let begin = ns.range(of: "\\begin{document}")
        if begin.location != NSNotFound { start = begin.upperBound }
        let close = ns.range(of: "\\end{document}", options: .backwards)
        if close.location != NSNotFound, close.location >= start { end = close.location }
        var count = 0
        var state = TeXLexState.initial
        var buffer: [UInt16] = []
        ns.enumerateSubstrings(in: NSRange(location: start, length: end - start), options: [.byLines, .substringNotRequired]) {
            _, range, _, _ in
            buffer = [UInt16](repeating: 0, count: range.length)
            ns.getCharacters(&buffer, range: range)
            buffer.withUnsafeBufferPointer { line in
                let (ranges, next) = proseRanges(line, state: state)
                state = next
                for r in ranges { count += words(in: line, r) }
            }
        }
        return count
    }

    static func words(in line: UnsafeBufferPointer<UInt16>, _ range: NSRange) -> Int {
        var count = 0
        var inWord = false
        for i in range.location..<range.upperBound {
            let c = line[i]
            // Letters, digits, apostrophes and hyphens inside a word.
            let isWordChar =
                (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c > 127 || (inWord && (c == 39 || c == 45))
            if isWordChar, !inWord { count += 1 }
            inWord = isWordChar
        }
        return count
    }
}
