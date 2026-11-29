public import Foundation

/// What a run of LaTeX source is, for coloring and for deciding where spell check runs.
public nonisolated enum TeXTokenKind: Sendable, CaseIterable {
    /// `\foo`
    case command
    /// `\section`, `\chapter`…, and their title argument.
    case heading
    /// The name in `\begin{name}` / `\end{name}`.
    case environment
    /// A key in `\label{…}`, `\ref{…}`, `\cite{…}`, or a path in `\input{…}`.
    case key
    /// Anything inside math: `$…$`, `\[…\]`, `equation`…
    case math
    /// `% …`
    case comment
    /// `{ } [ ]`
    case brace
    /// `& ~ ^ _ #`
    case special
    /// Inside `verbatim`, `lstlisting`, `minted`, `\verb|…|`.
    case verbatim
}

public nonisolated struct TeXToken: Equatable, Sendable {
    public var kind: TeXTokenKind
    /// UTF-16 offsets relative to the line start.
    public var start: Int
    public var end: Int
}

/// The lexer's state at a line boundary: whether we're in math or verbatim, and which.
public nonisolated struct TeXLexState: Hashable, Sendable {
    public enum Math: UInt8, Sendable { case none, inline, display, bracket, environment }
    public var math: Math = .none
    /// The math or verbatim environment we're inside, so only its own `\end` closes it.
    public var environment: String?
    public var verbatim = false
    public static let initial = TeXLexState()
}

/// A line-at-a-time LaTeX lexer. State carries across lines (math and verbatim spans), so
/// the highlighter caches it per line and re-lexes only what's on screen.
public nonisolated enum TeXLexer {
    public static let mathEnvironments: Set<String> = [
        "equation", "equation*", "align", "align*", "gather", "gather*", "multline", "multline*", "flalign", "flalign*",
        "alignat", "alignat*", "eqnarray", "eqnarray*", "math", "displaymath",
    ]
    public static let verbatimEnvironments: Set<String> = ["verbatim", "verbatim*", "lstlisting", "minted", "comment", "Verbatim"]
    static let headings: Set<String> = [
        "part", "chapter", "section", "subsection", "subsubsection", "paragraph", "subparagraph", "title", "frametitle",
    ]
    static let keyCommands: Set<String> = [
        "label", "ref", "eqref", "pageref", "autoref", "cref", "Cref", "nameref", "cite", "citep", "citet", "parencite",
        "textcite", "autocite", "footcite", "nocite", "input", "include", "includegraphics", "bibliography", "addbibresource",
        "usepackage", "documentclass", "RequirePackage", "includeonly", "subfile",
    ]

    /// Lexes one line (UTF-16 units, no newline). `tokens` may be `nil` to only advance state.
    public static func lex(_ line: UnsafeBufferPointer<UInt16>, state: TeXLexState, tokens: inout [TeXToken]?) -> TeXLexState {
        var state = state
        let n = line.count
        var i = 0
        func emit(_ kind: TeXTokenKind, _ start: Int, _ end: Int) {
            guard end > start else { return }
            if let last = tokens?.last, last.kind == kind, last.end == start {
                tokens![tokens!.count - 1].end = end
            } else {
                tokens?.append(TeXToken(kind: kind, start: start, end: end))
            }
        }
        func letters(from j: Int) -> Int {
            var k = j
            while k < n, isLetter(line[k]) { k += 1 }
            return k
        }
        /// Reads `{name}` starting at `j` (after optional spaces). Returns the name and the index past `}`.
        func braced(from j: Int) -> (name: String, open: Int, close: Int)? {
            var k = j
            while k < n, line[k] == 32 { k += 1 }
            guard k < n, line[k] == 123 else { return nil }  // {
            var m = k + 1
            while m < n, line[m] != 125 { m += 1 }  // }
            guard m < n else { return nil }
            return (String(utf16CodeUnits: Array(line[(k + 1)..<m]), count: m - k - 1), k, m)
        }

        if state.verbatim {
            // Only the matching \end{env} ends verbatim.
            let endTag = Array("\\end{\(state.environment ?? "verbatim")}".utf16)
            if let found = find(endTag, in: line) {
                emit(.verbatim, 0, found)
                emit(.command, found, found + 4)
                emit(.brace, found + 4, found + 5)
                emit(.environment, found + 5, found + endTag.count - 1)
                emit(.brace, found + endTag.count - 1, found + endTag.count)
                state = .initial
                i = found + endTag.count
            } else {
                emit(.verbatim, 0, n)
                return state
            }
        }

        while i < n {
            let c = line[i]
            let inMath = state.math != .none
            switch c {
            case 37:  // %
                emit(.comment, i, n)
                return state
            case 92:  // \
                let nameEnd = letters(from: i + 1)
                if nameEnd == i + 1 {
                    // A control symbol: \\, \$, \%, \[, \], \(, \), \{ …
                    let next = i + 1 < n ? line[i + 1] : 0
                    if next == 91 || next == 40 {  // \[ or \(
                        state.math = next == 91 ? .bracket : .inline
                        emit(.math, i, min(n, i + 2))
                    } else if (next == 93 || next == 41) && inMath {  // \] or \)
                        emit(.math, i, min(n, i + 2))
                        state.math = .none
                    } else {
                        emit(inMath ? .math : .command, i, min(n, i + 2))
                    }
                    i = min(n, i + 2)
                    continue
                }
                let name = String(utf16CodeUnits: Array(line[(i + 1)..<nameEnd]), count: nameEnd - i - 1)
                if name == "begin" || name == "end", let arg = braced(from: nameEnd) {
                    emit(.command, i, nameEnd)
                    emit(.brace, arg.open, arg.open + 1)
                    emit(.environment, arg.open + 1, arg.close)
                    emit(.brace, arg.close, arg.close + 1)
                    i = arg.close + 1
                    if name == "begin" {
                        if mathEnvironments.contains(arg.name), state.math == .none {
                            state.math = .environment
                            state.environment = arg.name
                        } else if verbatimEnvironments.contains(arg.name) {
                            state.verbatim = true
                            state.environment = arg.name
                            var rest: [TeXToken]? = tokens == nil ? nil : []
                            let tail = UnsafeBufferPointer(rebasing: line[i..<n])
                            state = lex(tail, state: state, tokens: &rest)
                            for t in rest ?? [] { emit(t.kind, t.start + i, t.end + i) }
                            return state
                        }
                    } else if state.math == .environment, state.environment == arg.name {
                        state.math = .none
                        state.environment = nil
                    }
                    continue
                }
                if name == "verb", nameEnd < n {
                    // \verb|…|: any delimiter.
                    let delimiter = line[nameEnd]
                    var k = nameEnd + 1
                    while k < n, line[k] != delimiter { k += 1 }
                    emit(.command, i, nameEnd)
                    emit(.verbatim, nameEnd, min(n, k + 1))
                    i = min(n, k + 1)
                    continue
                }
                if inMath, !["label", "ref", "eqref", "tag"].contains(name) {
                    emit(.math, i, nameEnd)
                    i = nameEnd
                    continue
                }
                if headings.contains(name) {
                    emit(.heading, i, nameEnd)
                    i = nameEnd
                    // The title, up to the matching brace on this line.
                    var k = i
                    if k < n, line[k] == 42 { k += 1 }  // *
                    if k < n, line[k] == 123, let close = matchingBrace(line, from: k) {
                        emit(.heading, i, close + 1)
                        i = close + 1
                    }
                    continue
                }
                emit(.command, i, nameEnd)
                i = nameEnd
                if keyCommands.contains(name) {
                    var k = i
                    if k < n, line[k] == 42 { k += 1 }
                    // Skip one optional [..]
                    if k < n, line[k] == 91 {
                        while k < n, line[k] != 93 { k += 1 }
                        if k < n { k += 1 }
                    }
                    if let arg = braced(from: k) {
                        emit(.brace, i, arg.open + 1)
                        emit(.key, arg.open + 1, arg.close)
                        emit(.brace, arg.close, arg.close + 1)
                        i = arg.close + 1
                    }
                }
                continue
            case 36:  // $
                let double = i + 1 < n && line[i + 1] == 36
                let width = double ? 2 : 1
                switch state.math {
                case .none:
                    state.math = double ? .display : .inline
                    emit(.math, i, i + width)
                case .inline where !double, .display where double:
                    emit(.math, i, i + width)
                    state.math = .none
                default:
                    emit(.math, i, i + width)
                }
                i += width
                continue
            case 123, 125, 91, 93:
                emit(inMath ? .math : .brace, i, i + 1)
            case 38, 126, 94, 95, 35:  // & ~ ^ _ #
                emit(inMath ? .math : .special, i, i + 1)
            default:
                if inMath { emit(.math, i, i + 1) }
            }
            i += 1
        }
        // Inline math never spans a paragraph break in TeX, but does span lines; keep it.
        return state
    }

    static func isLetter(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 64 }  // @ for package code

    static func matchingBrace(_ line: UnsafeBufferPointer<UInt16>, from open: Int) -> Int? {
        var depth = 0
        var k = open
        while k < line.count {
            switch line[k] {
            case 92: k += 1  // skip escaped char
            case 123: depth += 1
            case 125:
                depth -= 1
                if depth == 0 { return k }
            default: break
            }
            k += 1
        }
        return nil
    }

    static func find(_ needle: [UInt16], in line: UnsafeBufferPointer<UInt16>) -> Int? {
        guard needle.count <= line.count, !needle.isEmpty else { return nil }
        outer: for start in 0...(line.count - needle.count) {
            for (offset, unit) in needle.enumerated() where line[start + offset] != unit { continue outer }
            return start
        }
        return nil
    }

    /// Convenience for tests and one-off callers.
    public static func tokens(of line: String, state: TeXLexState = .initial) -> (tokens: [TeXToken], state: TeXLexState) {
        let units = Array(line.utf16)
        var out: [TeXToken]? = []
        let next = units.withUnsafeBufferPointer { lex($0, state: state, tokens: &out) }
        return (out ?? [], next)
    }
}
