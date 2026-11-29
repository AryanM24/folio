public import Foundation

/// Autocomplete for LaTeX: commands after `\`, environments in `\begin{`, label keys in
/// `\ref{`, citation keys in `\cite{` (from the project's `.bib` files) and file names in
/// `\input{` / `\includegraphics{`.
public nonisolated enum TeXCompletion {
    public enum Kind: String, Sendable { case command, environment, label, citation, file }

    public struct Item: Sendable, Equatable, Identifiable {
        public var label: String
        public var detail: String
        /// Snippet syntax (see ``TeXCatalog/expand(_:)``) that replaces ``Context/range``.
        public var insert: String
        public var kind: Kind
        public var id: String { kind.rawValue + ":" + label }
    }

    public struct Context: Sendable, Equatable {
        public var kind: Kind
        /// What's typed so far, without the `\` or the brace.
        public var prefix: String
        /// The source range the chosen item replaces.
        public var range: NSRange
        /// For `\begin{`: the command, so we know to also add `\end`. For `\end{`: true.
        public var closing: Bool = false
    }

    /// What the caret is completing, or `nil` if nothing.
    public static func context(in text: NSString, caret: Int) -> Context? {
        guard caret > 0, caret <= text.length else { return nil }
        let lineStart = text.lineRange(for: NSRange(location: caret - 1, length: 0)).location
        let floor = max(lineStart, caret - 300)
        var i = caret
        // Walk back over the word being typed.
        while i > floor {
            let c = text.character(at: i - 1)
            if TeXLexer.isLetter(c) || c == 42 || (c >= 48 && c <= 57) || c == 58 || c == 45 || c == 95 || c == 46 || c == 47 {
                i -= 1
            } else {
                break
            }
        }
        let word = text.substring(with: NSRange(location: i, length: caret - i))
        let before = i > 0 ? text.character(at: i - 1) : 0
        if before == 92 {  // \
            // Don't complete an escaped backslash pair `\\`.
            if i >= 2, text.character(at: i - 2) == 92 { return nil }
            guard !word.contains(":"), !word.contains("/"), !word.contains(".") else { return nil }
            return Context(kind: .command, prefix: word, range: NSRange(location: i - 1, length: caret - i + 1))
        }
        // Inside braces: find the `{` and the command before it, allowing `key1, key2, ke`.
        var j = i
        while j > floor {
            let c = text.character(at: j - 1)
            if c == 123 { break }  // {
            if c == 125 || c == 92 || c == 10 { return nil }  // } \ newline
            j -= 1
        }
        guard j > 0, text.character(at: j - 1) == 123 else { return nil }
        // The text between `{` and the caret, after the last comma.
        let inside = text.substring(with: NSRange(location: j, length: caret - j))
        let lastComma = inside.lastIndex(of: ",").map { inside.distance(from: inside.startIndex, to: $0) + 1 } ?? 0
        let keyStart = j + (inside.prefix(lastComma) as Substring).utf16.count
        var keyLocation = keyStart
        while keyLocation < caret, text.character(at: keyLocation) == 32 { keyLocation += 1 }
        let key = text.substring(with: NSRange(location: keyLocation, length: caret - keyLocation))
        // The command: letters before `{`, skipping one `[...]` and a `*`.
        var k = j - 1
        if k > 0, text.character(at: k - 1) == 93 {  // ]
            while k > floor, text.character(at: k - 1) != 91 { k -= 1 }
            k -= 1
        }
        if k > 0, text.character(at: k - 1) == 42 { k -= 1 }
        var m = k
        while m > floor, TeXLexer.isLetter(text.character(at: m - 1)) { m -= 1 }
        guard m > 0, text.character(at: m - 1) == 92, m < k else { return nil }
        let command = text.substring(with: NSRange(location: m, length: k - m))
        let range = NSRange(location: keyLocation, length: caret - keyLocation)
        switch command {
        case "begin": return Context(kind: .environment, prefix: key, range: range)
        case "end": return Context(kind: .environment, prefix: key, range: range, closing: true)
        default:
            if TeXStructure.referenceCommands.contains(command) { return Context(kind: .label, prefix: key, range: range) }
            if TeXStructure.citeCommands.contains(command) { return Context(kind: .citation, prefix: key, range: range) }
            if TeXStructure.includeCommands.contains(command) || command == "bibliography" || command == "addbibresource" {
                return Context(kind: .file, prefix: key, range: range, closing: command == "includegraphics")
            }
            return nil
        }
    }

    /// Everything completion can offer, gathered from the project.
    public struct Sources: Sendable {
        public var structure = TeXStructure()
        /// Labels from the other files of the project.
        public var projectLabels: [TeXStructure.Label] = []
        public var projectCommands: [String] = []
        public var bibliography: [BibTeX.Entry] = []
        /// Project-relative paths.
        public var files: [String] = []
        /// Is the caret in math? Math commands rank first then.
        public var inMath = false
        /// The innermost open environment at the caret, for `\end{`.
        public var openEnvironment: String?
        public init() {}
    }

    public static func items(for context: Context, sources: Sources, limit: Int = 60) -> [Item] {
        var items: [Item]
        switch context.kind {
        case .command:
            var seen = Set<String>()
            let catalog = TeXCatalog.commands
                .sorted { a, b in sources.inMath ? (a.math && !b.math) : (!a.math && b.math) }
                .filter { seen.insert($0.name).inserted }
                .map { Item(label: "\\" + $0.name, detail: $0.detail, insert: "\\" + $0.snippet, kind: .command) }
            let own = (sources.structure.commands + sources.projectCommands).filter { seen.insert($0).inserted }
                .map { Item(label: "\\" + $0, detail: "Defined in this project", insert: "\\" + $0, kind: .command) }
            items = own + catalog
        case .environment:
            if context.closing, let open = sources.openEnvironment {
                return [Item(label: open, detail: "Close the open environment", insert: open + "}$0", kind: .environment)]
            }
            var seen = Set<String>()
            let own = sources.structure.newEnvironments.filter { seen.insert($0).inserted }
                .map { Item(label: $0, detail: "Defined in this project", insert: "\($0)}\n\t$1\n\\end{\($0)}$0", kind: .environment) }
            let catalog = TeXCatalog.environments.filter { seen.insert($0.name).inserted }.map { env in
                let body = env.body.split(separator: "\n", omittingEmptySubsequences: false).map { "\t" + $0 }.joined(separator: "\n")
                return Item(
                    label: env.name, detail: env.detail, insert: "\(env.name)}\(env.argument)\n\(body)\n\\end{\(env.name)}$0",
                    kind: .environment)
            }
            items = own + catalog
        case .label:
            var seen = Set<String>()
            items = (sources.structure.labels + sources.projectLabels).filter { seen.insert($0.key).inserted }.map {
                Item(label: $0.key, detail: $0.context.isEmpty ? "Line \($0.line + 1)" : $0.context, insert: $0.key, kind: .label)
            }
        case .citation:
            items = sources.bibliography.map { entry in
                let who = [entry.shortAuthors, entry.year].filter { !$0.isEmpty }.joined(separator: ", ")
                return Item(
                    label: entry.key, detail: [who, entry.title].filter { !$0.isEmpty }.joined(separator: " · "), insert: entry.key,
                    kind: .citation)
            }
        case .file:
            let images = context.closing
            items = sources.files.filter { path in
                let ext = (path as NSString).pathExtension.lowercased()
                return images ? ["png", "jpg", "jpeg", "pdf", "eps", "svg"].contains(ext) : ["tex", "bib"].contains(ext)
            }.map { path in
                // \input and \includegraphics don't need the extension.
                let ext = (path as NSString).pathExtension.lowercased()
                let insert = ext == "tex" ? String(path.dropLast(4)) : path
                return Item(label: path, detail: "File", insert: insert, kind: .file)
            }
        }
        return rank(items, prefix: context.prefix, limit: limit)
    }

    /// Prefix matches first (in catalog order), then case-insensitive prefix, then substring.
    static func rank(_ items: [Item], prefix: String, limit: Int) -> [Item] {
        guard !prefix.isEmpty else { return Array(items.prefix(limit)) }
        let lower = prefix.lowercased()
        func name(_ item: Item) -> String { item.label.hasPrefix("\\") ? String(item.label.dropFirst()) : item.label }
        var exact: [Item] = []
        var folded: [Item] = []
        var contains: [Item] = []
        for item in items {
            let n = name(item)
            if n.hasPrefix(prefix) {
                exact.append(item)
            } else if n.lowercased().hasPrefix(lower) {
                folded.append(item)
            } else if n.lowercased().contains(lower) {
                contains.append(item)
            }
        }
        // Shortest first, keeping catalog order among equals.
        exact = exact.enumerated().sorted { (name($0.element).count, $0.offset) < (name($1.element).count, $1.offset) }.map(\.element)
        return Array((exact + folded + contains).prefix(limit))
    }
}
