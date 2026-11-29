public import Foundation

/// Everything the editor knows about a `.tex` file's structure, from one fast pass over the
/// source: the outline, labels, citations, included files, environments (for folding and
/// `\begin`/`\end` matching) and the user's own commands (for autocomplete).
///
/// Lines are zero-based; `location` values are UTF-16 offsets into the source.
public nonisolated struct TeXStructure: Sendable, Equatable {
    public struct Section: Sendable, Equatable, Identifiable {
        public var level: Int
        public var command: String
        public var title: String
        public var line: Int
        public var location: Int
        public var id: Int { location }
    }
    public struct Label: Sendable, Equatable {
        public var key: String
        public var line: Int
        /// The nearest heading or environment, so autocomplete can say what the label points at.
        public var context: String
    }
    public struct Reference: Sendable, Equatable {
        public var command: String
        public var keys: [String]
        public var line: Int
    }
    public struct Include: Sendable, Equatable {
        public var command: String
        public var path: String
        public var line: Int
    }
    /// One `\begin{name}` … `\end{name}` pair.
    public struct Block: Sendable, Equatable {
        public var name: String
        public var beginLine: Int
        public var endLine: Int
        /// Offset of the `\` of `\begin` and of `\end`.
        public var begin: Int
        public var end: Int
    }
    /// A `\begin` or `\end` with no partner.
    public struct Unmatched: Sendable, Equatable {
        public var name: String
        public var line: Int
        public var isBegin: Bool
    }

    public var documentClass: String?
    public var packages: [String] = []
    public var sections: [Section] = []
    public var labels: [Label] = []
    public var references: [Reference] = []
    public var citations: [Reference] = []
    public var includes: [Include] = []
    public var bibliographies: [String] = []
    public var blocks: [Block] = []
    public var unmatched: [Unmatched] = []
    /// `\newcommand{\foo}`, `\def\foo`, `\DeclareMathOperator{\foo}`… names without the backslash.
    public var commands: [String] = []
    public var newEnvironments: [String] = []
    /// `% !TEX root = main.tex`
    public var magicRoot: String?
    public var lineCount = 1

    public init() {}

    public var hasDocument: Bool { documentClass != nil }

    static let sectionLevels: [String: Int] = [
        "part": 0, "chapter": 1, "section": 2, "subsection": 3, "subsubsection": 4, "paragraph": 5, "subparagraph": 6, "frametitle": 4,
    ]
    static let referenceCommands: Set<String> = ["ref", "eqref", "pageref", "autoref", "cref", "Cref", "nameref", "vref"]
    static let citeCommands: Set<String> = [
        "cite", "citep", "citet", "citealp", "citeauthor", "citeyear", "parencite", "textcite", "autocite", "footcite", "nocite",
        "Cite", "Textcite", "Parencite", "smartcite", "supercite",
    ]
    static let includeCommands: Set<String> = ["input", "include", "subfile", "includegraphics", "includepdf"]

    /// Parses `text`. ~2 ms for a 100-page thesis on an M-series Mac.
    public static func parse(_ text: String) -> TeXStructure {
        let units = Array(text.utf16)
        return units.withUnsafeBufferPointer { parse($0) }
    }

    public static func parse(_ s: UnsafeBufferPointer<UInt16>) -> TeXStructure {
        var out = TeXStructure()
        let n = s.count
        var i = 0
        var line = 0
        var stack: [(name: String, line: Int, location: Int)] = []
        var lastContext = ""
        var verbatimEnd: [UInt16]?

        func string(_ a: Int, _ b: Int) -> String { String(utf16CodeUnits: Array(s[a..<b]), count: b - a) }
        func skipSpaces(_ j: Int) -> Int {
            var k = j
            while k < n, s[k] == 32 || s[k] == 9 { k += 1 }
            return k
        }
        /// `{…}` balanced, possibly across lines; returns content range and index past `}`.
        func group(_ j: Int, open: UInt16 = 123, close: UInt16 = 125) -> (a: Int, b: Int, next: Int)? {
            let k = skipSpaces(j)
            guard k < n, s[k] == open else { return nil }
            var depth = 0
            var m = k
            while m < n {
                let c = s[m]
                if c == 92 {
                    m += 2
                    continue
                }
                if c == open { depth += 1 }
                if c == close {
                    depth -= 1
                    if depth == 0 { return (k + 1, m, m + 1) }
                }
                m += 1
            }
            return nil
        }
        /// Moves past an argument, counting the line breaks inside it.
        func jump(_ target: Int) {
            while i < target {
                if s[i] == 10 { line += 1 }
                i += 1
            }
        }
        func keys(_ raw: String) -> [String] {
            raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }

        while i < n {
            let c = s[i]
            if let endTag = verbatimEnd {
                // Inside verbatim: only look for its \end.
                if c == 10 { line += 1 }
                if c == 92, i + endTag.count <= n, Array(s[i..<(i + endTag.count)]) == endTag {
                    verbatimEnd = nil
                    continue
                }
                i += 1
                continue
            }
            switch c {
            case 10:
                line += 1
                i += 1
            case 37:  // % comment: also look for the magic root comment
                var k = i
                while k < n, s[k] != 10 { k += 1 }
                let comment = string(i, k)
                if out.magicRoot == nil, let range = comment.range(of: "!TEX root", options: .caseInsensitive) {
                    let rest = comment[range.upperBound...].drop { $0 == " " || $0 == "=" }
                    let root = rest.trimmingCharacters(in: .whitespaces)
                    if !root.isEmpty { out.magicRoot = root }
                }
                i = k
            case 92:  // \
                var k = i + 1
                while k < n, TeXLexer.isLetter(s[k]) { k += 1 }
                if k == i + 1 {
                    i += 2
                    continue
                }
                let name = string(i + 1, k)
                let start = i
                var after = k
                if after < n, s[after] == 42 { after += 1 }  // starred
                // One optional argument.
                if let opt = group(after, open: 91, close: 93) { after = opt.next }
                i = k
                if let level = sectionLevels[name], let arg = group(after) {
                    let title = clean(string(arg.a, arg.b))
                    out.sections.append(Section(level: level, command: name, title: title, line: line, location: start))
                    lastContext = title
                    jump(arg.next)
                    continue
                }
                switch name {
                case "begin", "end":
                    guard let arg = group(k) else { continue }
                    let env = string(arg.a, arg.b)
                    if name == "begin" {
                        stack.append((env, line, start))
                        if TeXLexer.verbatimEnvironments.contains(env) {
                            verbatimEnd = Array("\\end{\(env)}".utf16)
                        }
                        if !["document", "itemize", "enumerate"].contains(env) { lastContext = env }
                    } else if let index = stack.lastIndex(where: { $0.name == env }) {
                        // Anything opened after the partner was never closed.
                        for open in stack[(index + 1)...] {
                            out.unmatched.append(Unmatched(name: open.name, line: open.line, isBegin: true))
                        }
                        let open = stack[index]
                        stack.removeSubrange(index...)
                        out.blocks.append(Block(name: env, beginLine: open.line, endLine: line, begin: open.location, end: start))
                    } else {
                        out.unmatched.append(Unmatched(name: env, line: line, isBegin: false))
                    }
                    jump(arg.next)
                case "documentclass":
                    if let arg = group(after) { out.documentClass = string(arg.a, arg.b).trimmingCharacters(in: .whitespaces) }
                case "usepackage", "RequirePackage":
                    if let arg = group(after) { out.packages += keys(string(arg.a, arg.b)) }
                case "label":
                    if let arg = group(after) {
                        out.labels.append(
                            Label(key: string(arg.a, arg.b).trimmingCharacters(in: .whitespaces), line: line, context: lastContext))
                        jump(arg.next)
                    }
                case "bibliography", "addbibresource", "addglobalbib":
                    if let arg = group(after) { out.bibliographies += keys(string(arg.a, arg.b)) }
                case "newcommand", "renewcommand", "providecommand", "DeclareMathOperator", "DeclareRobustCommand", "NewDocumentCommand":
                    var j = skipSpaces(after)
                    if j < n, s[j] == 123 { j += 1 }
                    j = skipSpaces(j)
                    if j < n, s[j] == 92 {
                        var m = j + 1
                        while m < n, TeXLexer.isLetter(s[m]) { m += 1 }
                        if m > j + 1 { out.commands.append(string(j + 1, m)) }
                    }
                case "def", "gdef", "edef", "let":
                    let j = skipSpaces(k)
                    if j < n, s[j] == 92 {
                        var m = j + 1
                        while m < n, TeXLexer.isLetter(s[m]) { m += 1 }
                        if m > j + 1 { out.commands.append(string(j + 1, m)) }
                    }
                case "newenvironment", "renewenvironment", "newtheorem", "NewDocumentEnvironment":
                    if let arg = group(after) { out.newEnvironments.append(string(arg.a, arg.b)) }
                default:
                    if referenceCommands.contains(name), let arg = group(after) {
                        out.references.append(Reference(command: name, keys: keys(string(arg.a, arg.b)), line: line))
                        jump(arg.next)
                    } else if citeCommands.contains(name) {
                        // \cite[p.~4][see]{key}: a second optional argument is allowed.
                        var j = after
                        if let opt = group(j, open: 91, close: 93) { j = opt.next }
                        if let arg = group(j) {
                            out.citations.append(Reference(command: name, keys: keys(string(arg.a, arg.b)), line: line))
                            jump(arg.next)
                        }
                    } else if includeCommands.contains(name), let arg = group(after) {
                        out.includes.append(
                            Include(command: name, path: string(arg.a, arg.b).trimmingCharacters(in: .whitespaces), line: line))
                        jump(arg.next)
                    }
                }
            default:
                i += 1
            }
        }
        for open in stack { out.unmatched.append(Unmatched(name: open.name, line: open.line, isBegin: true)) }
        out.unmatched.sort { $0.line < $1.line }
        out.blocks.sort { $0.begin < $1.begin }
        out.lineCount = line + 1
        return out
    }

    /// A heading title as people read it: no commands, no braces, single spaces.
    static func clean(_ raw: String) -> String {
        var out = ""
        var skipping = false
        for ch in raw {
            if ch == "\\" {
                skipping = true
                continue
            }
            if skipping {
                if ch.isLetter { continue }
                skipping = false
                if ch == " " { continue }
            }
            if ch == "{" || ch == "}" || ch == "$" { continue }
            out.append(ch == "~" || ch.isNewline ? " " : ch)
        }
        return out.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    // MARK: Folding

    /// A region that can collapse to its first line.
    public struct Fold: Sendable, Equatable, Hashable {
        public var startLine: Int
        public var endLine: Int
        public var title: String
    }

    /// Sections fold to the next heading of the same or a higher level; environments fold to their `\end`.
    public var folds: [Fold] {
        var out: [Fold] = []
        let documentEnd = blocks.first { $0.name == "document" }?.endLine ?? lineCount
        for (index, section) in sections.enumerated() {
            let next = sections[(index + 1)...].first { $0.level <= section.level }
            let end = (next.map { $0.line - 1 } ?? documentEnd - 1)
            if end > section.line { out.append(Fold(startLine: section.line, endLine: end, title: section.title)) }
        }
        for block in blocks where block.endLine > block.beginLine && block.name != "document" {
            out.append(Fold(startLine: block.beginLine, endLine: block.endLine, title: block.name))
        }
        return out.sorted { ($0.startLine, -$0.endLine) < ($1.startLine, -$1.endLine) }
    }

    /// The `\begin`/`\end` partner of the one at `location` (the offset of its backslash).
    public func partner(of location: Int) -> Int? {
        if let block = blocks.first(where: { $0.begin == location }) { return block.end }
        if let block = blocks.first(where: { $0.end == location }) { return block.begin }
        return nil
    }
}
