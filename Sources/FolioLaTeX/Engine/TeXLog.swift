public import Foundation

/// One problem from a compile, pinned to a line, in words people understand.
public nonisolated struct TeXDiagnostic: Sendable, Equatable, Hashable, Identifiable {
    public enum Severity: String, Sendable, Codable, Comparable {
        case error, warning
        /// Overfull and underfull boxes: layout, not correctness.
        case badbox
        public static func < (a: Severity, b: Severity) -> Bool {
            let order: [Severity] = [.error, .warning, .badbox]
            return order.firstIndex(of: a)! < order.firstIndex(of: b)!
        }
    }

    public enum Fix: Sendable, Equatable, Hashable {
        /// Add `\usepackage{name}` to the preamble.
        case addPackage(String)
        /// Replace `\old` with `\new` on the diagnostic's line.
        case replaceCommand(old: String, new: String)
        /// Insert `\end{name}` after the diagnostic's line.
        case insertEnd(String)
        /// Replace a key inside `\ref{…}` / `\cite{…}` on the line.
        case replaceKey(old: String, new: String)

        public var title: String {
            switch self {
            case .addPackage(let p): "Add \\usepackage{\(p)}"
            case .replaceCommand(_, let new): "Change to \\\(new)"
            case .insertEnd(let env): "Insert \\end{\(env)}"
            case .replaceKey(_, let new): "Change to \(new)"
            }
        }
    }

    public var severity: Severity
    /// As the log names it: relative to the root file's folder, or absolute.
    public var file: String?
    /// One-based, as editors and TeX number lines. `nil` when TeX didn't say.
    public var line: Int?
    /// Plain English.
    public var message: String
    /// TeX's own words, for people who know them and for searching the web.
    public var raw: String
    public var fix: Fix?

    public var id: String { "\(severity.rawValue):\(file ?? ""):\(line ?? 0):\(raw)" }
}

/// Reads a TeX `.log` (pdfTeX, XeTeX, LuaTeX, Tectonic) into ``TeXDiagnostic``s.
public nonisolated enum TeXLog {
    /// `known` gives commands, labels and citation keys the project has, for "did you mean" fixes.
    public struct Known: Sendable {
        public var commands: [String] = []
        public var labels: [String] = []
        public var citations: [String] = []
        public init() {}
    }

    public static func parse(_ log: String, rootFolder: URL? = nil, known: Known = Known()) -> [TeXDiagnostic] {
        let lines = unwrap(log.components(separatedBy: .newlines))
        var out: [TeXDiagnostic] = []
        var files: [String] = []
        var index = 0

        func add(_ d: TeXDiagnostic) {
            if !out.contains(where: { $0.raw == d.raw && $0.line == d.line && $0.file == d.file }) { out.append(d) }
        }

        while index < lines.count {
            let line = lines[index]
            // file:line: message (-file-line-error)
            if let match = fileLineError(line) {
                var raw = match.message
                var context: String?
                var k = index + 1
                while k < lines.count, k < index + 12, !lines[k].hasPrefix("! "), fileLineError(lines[k]) == nil {
                    if lines[k].hasPrefix("l.") {
                        context = lines[k]
                        break
                    }
                    k += 1
                }
                if raw.hasSuffix(".") { raw.removeLast() }
                add(error(raw, file: match.file, line: match.line, context: context, known: known))
                index = context != nil ? k + 1 : index + 1
                continue
            }
            if line.hasPrefix("! ") {
                var raw = String(line.dropFirst(2))
                // Some errors continue on the next line ("! LaTeX Error: ... \n\nSee the LaTeX manual").
                var k = index + 1
                var number: Int?
                var context: String?
                while k < lines.count, k < index + 20 {
                    let next = lines[k]
                    if next.hasPrefix("l."), let n = Int(next.dropFirst(2).prefix { $0.isNumber }) {
                        number = n
                        context = next
                        break
                    }
                    if next.hasPrefix("! ") { break }
                    if raw.hasSuffix("on input line"), let n = Int(next.prefix { $0.isNumber }) { number = n }
                    k += 1
                }
                if let range = raw.range(of: #"on input line (\d+)"#, options: .regularExpression) {
                    number = number ?? Int(raw[range].filter(\.isNumber))
                }
                if raw.hasSuffix(".") { raw.removeLast() }
                add(error(raw, file: files.last, line: number, context: context, known: known))
                index = (number != nil ? k : index) + 1
                continue
            }
            if let warning = warning(lines, at: index, file: files.last, known: known) {
                if let d = warning.diagnostic { add(d) }
                index = warning.next
                continue
            }
            if line.hasPrefix("Overfull \\") || line.hasPrefix("Underfull \\") {
                let number = line.range(of: #"lines? (\d+)"#, options: .regularExpression).flatMap {
                    Int(line[$0].filter(\.isNumber).prefix(6))
                }
                let lineNumber =
                    line.range(of: #"(?:at lines? )(\d+)"#, options: .regularExpression).map {
                        Int(line[$0].drop { !$0.isNumber }.prefix { $0.isNumber }) ?? 0
                    } ?? number
                let over = line.hasPrefix("Overfull")
                let amount = line.range(of: #"\(([\d.]+)pt too (wide|high)\)"#, options: .regularExpression).map {
                    String(line[$0].dropFirst().prefix { $0 != "p" })
                }
                let message =
                    over
                    ? "This line sticks out past the margin\(amount.map { " by \($0) pt" } ?? ""). Rephrase it, allow a hyphen with \\-, or let a long URL break"
                    : "This line is stretched too loosely. Often from a forced \\\\ or a short paragraph; usually safe to ignore"
                add(TeXDiagnostic(severity: .badbox, file: files.last, line: lineNumber, message: message, raw: line, fix: nil))
            }
            // Track the file stack: `(./chapters/intro.tex` opens, `)` closes.
            trackFiles(line, &files, rootFolder: rootFolder)
            index += 1
        }
        return out
    }

    /// Tectonic also prints `error: file.tex:12: message` on stderr; used when there's no log.
    public static func parseTectonicOutput(_ text: String, known: Known = Known()) -> [TeXDiagnostic] {
        var out: [TeXDiagnostic] = []
        for line in text.components(separatedBy: .newlines) {
            for (prefix, severity) in [("error: ", TeXDiagnostic.Severity.error), ("warning: ", .warning)] where line.hasPrefix(prefix) {
                let rest = String(line.dropFirst(prefix.count))
                if var match = fileLineError(rest) {
                    if match.message.hasPrefix("! ") { match.message.removeFirst(2) }
                    if match.message.hasSuffix(".") { match.message.removeLast() }
                    var d =
                        severity == .error
                        ? error(match.message, file: match.file, line: match.line, context: nil, known: known)
                        : TeXDiagnostic(severity: .warning, file: match.file, line: match.line, message: match.message, raw: match.message)
                    if match.message.hasPrefix("Overfull") || match.message.hasPrefix("Underfull") { d.severity = .badbox }
                    if !out.contains(d) { out.append(d) }
                } else if severity == .error, !rest.hasPrefix("something bad happened"), !rest.hasPrefix("the XeTeX engine"),
                    !rest.hasPrefix("halted on")
                {
                    out.append(TeXDiagnostic(severity: .error, file: nil, line: nil, message: plainTectonic(rest), raw: rest))
                }
            }
        }
        return out
    }

    static func plainTectonic(_ raw: String) -> String {
        if raw.contains("failed to open") || raw.contains("not found") { return "A file the document needs couldn’t be found: \(raw)" }
        if raw.contains("network") || raw.contains("connect") || raw.contains("resolve") {
            return
                "Tectonic couldn’t download a package it needs. Check your internet connection, or allow downloads in the compile settings"
        }
        return raw.prefix(1).uppercased() + raw.dropFirst()
    }

    // MARK: Errors

    static func error(_ raw: String, file: String?, line: Int?, context: String?, known: Known) -> TeXDiagnostic {
        var d = TeXDiagnostic(severity: .error, file: file, line: line, message: raw, raw: raw)
        let lower = raw.lowercased()
        if raw.hasPrefix("Undefined control sequence") {
            // The undefined command is the last one before the break in TeX's context line.
            let command = context.flatMap(lastCommand(in:))
            if let command {
                d.message = "\\\(command) isn’t a command LaTeX knows"
                if let package = TeXCatalog.package(forCommand: command) {
                    d.message += ". It comes from the \(package) package"
                    d.fix = .addPackage(package)
                } else if let near = nearest(command, in: TeXCatalog.commands.map(\.name) + known.commands) {
                    d.message += ". Did you mean \\\(near)?"
                    d.fix = .replaceCommand(old: command, new: near)
                } else {
                    d.message += ". Check the spelling, or define it with \\newcommand"
                }
            } else {
                d.message = "A command here isn’t one LaTeX knows. Check the spelling, or load the package that defines it"
            }
        } else if let name = quoted(raw, after: "LaTeX Error: File `"), raw.contains("not found") {
            let package = name.hasSuffix(".sty") ? String(name.dropLast(4)) : nil
            d.message =
                package.map {
                    "The \($0) package isn’t installed. Install it with your TeX distribution, or use Tectonic, which fetches packages for you"
                }
                ?? "The file “\(name)” couldn’t be found. Check the name and that it’s in the project folder"
        } else if let env = between(raw, "LaTeX Error: Environment ", " undefined") {
            d.message = "There’s no environment called “\(env)”"
            if let package = TeXCatalog.package(forEnvironment: env) {
                d.message += ". It comes from the \(package) package"
                d.fix = .addPackage(package)
            }
        } else if raw.contains("\\begin{"), raw.contains("ended by \\end{") {
            let open = between(raw, "\\begin{", "}") ?? "?"
            let close = raw.components(separatedBy: "ended by \\end{").last?.prefix { $0 != "}" } ?? "?"
            d.message = "\\begin{\(open)} is closed by \\end{\(close)}. Every \\begin needs its own matching \\end"
            if let begin = raw.range(of: #"on input line (\d+)"#, options: .regularExpression) {
                d.message += " (it opened on line \(raw[begin].filter(\.isNumber)))"
            }
            d.fix = .insertEnd(open)
        } else if lower.hasPrefix("missing $ inserted") {
            d.message = "Math symbols like ^, _ or \\alpha need to be inside math. Wrap the formula in $…$"
        } else if lower.hasPrefix("extra }, or forgotten $") || lower.hasPrefix("too many }'s") {
            d.message = "There’s a } without a matching {. Remove it, or add the missing {"
        } else if lower.hasPrefix("missing } inserted") {
            d.message = "A { is never closed. Add the missing }"
        } else if lower.hasPrefix("missing { inserted") {
            d.message = "Something here needs to be in braces, like the argument of ^ or _"
        } else if lower.hasPrefix("extra alignment tab") {
            d.message = "This table row has more & cells than the table has columns. Remove an &, or add a column to the tabular spec"
        } else if lower.hasPrefix("misplaced alignment tab") {
            d.message = "A & is outside a table. Use \\& for an ampersand in text"
        } else if lower.hasPrefix("paragraph ended before") {
            let command = between(raw, "before \\", " was complete") ?? "a command"
            d.message = "The argument of \\\(command) runs into a blank line. A } is probably missing"
        } else if lower.contains("there's no line here to end") {
            d.message = "A \\\\ line break has no line to end. Remove it, or use \\vspace for space between paragraphs"
        } else if lower.contains("can be used only in preamble") {
            d.message = "This command only works before \\begin{document}. Move it to the preamble"
        } else if lower.contains("missing \\begin{document}") {
            d.message = "Text appears before \\begin{document}. Move it into the document body"
        } else if lower.contains("emergency stop") || lower.contains("job aborted") {
            d.message = "LaTeX stopped. Fix the first error above and compile again"
        } else if lower.contains("lonely \\item") {
            d.message = "\\item is only allowed inside a list like itemize or enumerate"
        } else if lower.contains("command") && lower.contains("already defined") {
            d.message = "This command is defined twice. Use \\renewcommand to change an existing one"
        } else if lower.hasPrefix("latex error: ") {
            d.message = String(raw.dropFirst("LaTeX Error: ".count))
        }
        return d
    }

    // MARK: Warnings

    static func warning(_ lines: [String], at index: Int, file: String?, known: Known) -> (diagnostic: TeXDiagnostic?, next: Int)? {
        let first = lines[index]
        let isLaTeX = first.hasPrefix("LaTeX Warning: ")
        let isPackage = first.hasPrefix("Package ") && first.contains(" Warning: ")
        let isClass = first.hasPrefix("Class ") && first.contains(" Warning: ")
        guard isLaTeX || isPackage || isClass else { return nil }
        // Warnings continue until a blank line; package ones prefix continuations with "(pkg)".
        var text = first
        var k = index + 1
        while k < lines.count, !lines[k].trimmingCharacters(in: .whitespaces).isEmpty, k < index + 8 {
            var next = lines[k]
            if next.hasPrefix("("), let close = next.firstIndex(of: ")") { next = String(next[next.index(after: close)...]) }
            text += " " + next.trimmingCharacters(in: .whitespaces)
            k += 1
        }
        let body = String(text[text.range(of: "Warning: ")!.upperBound...])
        let number = body.range(of: #"on input line (\d+)"#, options: .regularExpression).flatMap { Int(body[$0].filter(\.isNumber)) }
        var d = TeXDiagnostic(severity: .warning, file: file, line: number, message: body, raw: body, fix: nil)
        if body.hasPrefix("There were undefined references") || body.hasPrefix("There were multiply-defined labels")
            || body.contains("Rerun to get") || body.hasPrefix("Label(s) may have changed") || body.contains("Please (re)run")
            || body.hasPrefix("Unused global option") || body.contains("Font shape")
        {
            return (nil, k)  // summaries and rerun notes: the compiler handles reruns
        }
        if let key = quoted(body, after: "Reference `") {
            d.message = "There’s no \\label{\(key)}, so this reference prints as ??"
            if let near = nearest(key, in: known.labels) {
                d.message += ". Did you mean \(near)?"
                d.fix = .replaceKey(old: key, new: near)
            }
        } else if let key = quoted(body, after: "Citation `") {
            d.message = "“\(key)” isn’t in your .bib files, so this citation prints as ?"
            if let near = nearest(key, in: known.citations) {
                d.message += ". Did you mean \(near)?"
                d.fix = .replaceKey(old: key, new: near)
            }
        } else if let key = quoted(body, after: "Label `"), body.contains("multiply defined") {
            d.message = "\\label{\(key)} is used more than once, so references to it may point to the wrong place"
        } else if body.contains("float specifier changed") {
            d.message = "LaTeX couldn’t place this float exactly here and moved it. Try [htbp] instead of [h]"
        } else if body.hasPrefix("Float too large") {
            d.message = "This figure or table is taller than the page. Make it smaller"
        } else if let range = body.range(of: #" on input line \d+\.?"#, options: .regularExpression) {
            d.message = String(body[..<range.lowerBound])
        }
        return (d, k)
    }

    // MARK: Helpers

    /// TeX wraps log lines at 79 characters (`max_print_line`); join them back.
    static func unwrap(_ lines: [String]) -> [String] {
        // Folio sets max_print_line, and Tectonic never wraps: then any line may be 79 long.
        if lines.contains(where: { $0.utf8.count > 79 }) { return lines }
        var out: [String] = []
        var carry = ""
        for line in lines {
            if line.utf8.count == 79 {
                carry += line
                continue
            }
            out.append(carry + line)
            carry = ""
        }
        if !carry.isEmpty { out.append(carry) }
        return out
    }

    static func fileLineError(_ line: String) -> (file: String, line: Int, message: String)? {
        guard
            let range = line.range(
                of: #"^([^:]+?\.(?:tex|sty|cls|ltx|bib|bbl|aux|dtx)|\.?/?[^ :]+):(\d+): (.+)$"#, options: .regularExpression),
            range.lowerBound == line.startIndex
        else { return nil }
        let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let number = Int(parts[1]) else { return nil }
        return (String(parts[0]), number, parts[2].trimmingCharacters(in: .whitespaces))
    }

    static func trackFiles(_ line: String, _ files: inout [String], rootFolder: URL?) {
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "(" {
                var j = i + 1
                while j < chars.count, !" ()[]{}\"".contains(chars[j]) { j += 1 }
                let name = String(chars[(i + 1)..<j])
                if looksLikeFile(name, rootFolder: rootFolder) {
                    files.append(name)
                    i = j
                    continue
                }
                // Not a file: still a paren that a later `)` closes.
                files.append(files.last ?? "")
            } else if c == ")" {
                if !files.isEmpty { files.removeLast() }
            }
            i += 1
        }
    }

    static func looksLikeFile(_ name: String, rootFolder: URL?) -> Bool {
        guard !name.isEmpty else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        if [
            "tex", "sty", "cls", "clo", "def", "cfg", "fd", "aux", "bbl", "ltx", "toc", "lof", "lot", "out", "nav", "snm", "dtx", "ldf",
            "map", "enc", "tfm",
        ].contains(ext) {
            return true
        }
        // Tectonic names \input files without their extension: `(chap`.
        if ext.isEmpty, let rootFolder, name.first?.isLetter == true || name.hasPrefix(".") || name.hasPrefix("/") {
            return FileManager.default.fileExists(atPath: rootFolder.appending(path: name + ".tex").path)
        }
        return name.hasPrefix("/") || name.hasPrefix("./")
    }

    static func lastCommand(in context: String) -> String? {
        // "l.7 \foo" or "l.12 Some text \badcmd" — the break is at the end.
        var body = context
        if let space = body.firstIndex(of: " ") { body = String(body[body.index(after: space)...]) }
        guard let slash = body.lastIndex(of: "\\") else { return nil }
        let name = body[body.index(after: slash)...].prefix { $0.isLetter || $0 == "@" }
        return name.isEmpty ? nil : String(name)
    }

    static func quoted(_ text: String, after marker: String) -> String? {
        guard let start = text.range(of: marker) else { return nil }
        let rest = text[start.upperBound...]
        guard let end = rest.firstIndex(where: { $0 == "'" || $0 == "’" }) else { return nil }
        return String(rest[..<end])
    }

    static func between(_ text: String, _ a: String, _ b: String) -> String? {
        guard let start = text.range(of: a), let end = text[start.upperBound...].range(of: b) else { return nil }
        return String(text[start.upperBound..<end.lowerBound])
    }

    /// The closest name within a small edit distance, for "did you mean".
    static func nearest(_ word: String, in candidates: [String]) -> String? {
        let limit = word.count <= 4 ? 1 : 2
        var best: (String, Int)?
        for candidate in Set(candidates) where candidate != word && abs(candidate.count - word.count) <= limit {
            let distance = levenshtein(word, candidate)
            if distance <= limit, distance < (best?.1 ?? .max) { best = (candidate, distance) }
        }
        return best?.0
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var previous = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...max(b.count, 1) where !b.isEmpty {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return a.isEmpty ? b.count : previous[b.count]
    }
}
