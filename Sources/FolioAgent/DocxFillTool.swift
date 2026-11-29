import FolioConvert
import FolioDocs
import Foundation

// folio_docx_fill: find and replace (and {{placeholder}} templating) inside Word and
// PowerPoint files, editing the XML text runs in place so styles, tables, images, comments
// and tracked changes survive. What agents otherwise write python-docx or python-pptx for,
// where a placeholder split across runs ("{{na" + "me}}") silently fails to match.

extension MCPTools {
    static let docxFill = MCPTool(
        name: "folio_docx_fill",
        definition: definition(
            "folio_docx_fill", title: "Fill a Word or PowerPoint template",
            description:
                "Use instead of python-docx or python-pptx to fill templates or find and replace text in .docx and .pptx (body, tables, headers, footers, footnotes, slides and notes). Matches across formatting runs, so {{name}} is found even when Word split it; the replacement takes the formatting of the match's first character. Everything else in the file (styles, images, comments, tracked changes, fields) is left byte-for-byte alone, and deleted tracked text is never touched. Writes a new file and reports how many times each key matched; dry_run=true only counts. Never modifies the input.",
            input: [
                "type": "object",
                "properties": [
                    "path": ["type": "string"],
                    "replacements": [
                        "type": "object", "additionalProperties": ["type": "string"],
                        "description":
                            "Exact text to new text, e.g. {\"{{client}}\": \"Acme\", \"2025\": \"2026\"}. Longer keys are matched first.",
                    ],
                    "ignore_case": ["type": "boolean", "default": false],
                    "dry_run": ["type": "boolean", "default": false],
                    "output": ["type": "string", "description": "Default: “<name> filled.docx” next to the input. Never overwritten."],
                ],
                "required": ["path", "replacements"],
            ],
            output: [
                "type": "object",
                "properties": [
                    "path": ["type": "string"], "output": ["type": "string"],
                    "counts": ["type": "object", "additionalProperties": ["type": "integer"]],
                    "total": ["type": "integer"], "unmatched": ["type": "array", "items": ["type": "string"]],
                    "parts": ["type": "array", "items": ["type": "string"]], "dry_run": ["type": "boolean"],
                    "duration_ms": ["type": "integer"],
                ],
                "required": ["path", "counts", "total", "duration_ms"],
            ],
            readOnly: false, idempotent: false)
    ) { args, context in
        guard let raw = args.values["replacements"]?.object, !raw.isEmpty else {
            throw ArgumentError("“replacements” needs at least one find: replace pair.")
        }
        var pairs: [String: String] = [:]
        for (key, value) in raw {
            guard !key.isEmpty else { throw ArgumentError("A replacement key can't be empty.") }
            switch value {
            case .string(let s): pairs[key] = s
            case .int(let i): pairs[key] = String(i)
            case .double(let d): pairs[key] = String(d)
            default: throw ArgumentError("Replacement for “\(key)” must be a string.")
            }
        }
        return await Agent.docxFill(
            try args.requiredString("path"), replacements: pairs, ignoreCase: try args.bool("ignore_case") ?? false,
            dryRun: try args.bool("dry_run") ?? false, output: try args.string("output"), context: context)
    }
}

extension Agent {
    static func docxFill(
        _ path: String, replacements: [String: String], ignoreCase: Bool = false, dryRun: Bool = false, output: String? = nil,
        context: ToolContext
    ) async -> ToolOutput {
        let start = ContinuousClock.now
        do {
            let url = try existingFile(path, context: context)
            let ext = url.pathExtension.lowercased()
            guard ext == "docx" || ext == "pptx" || ext == "docm" || ext == "pptm" else {
                throw ConvertError(
                    .unsupportedInput, "folio_docx_fill edits .docx and .pptx files, not “.\(url.pathExtension)”.",
                    hint: "Convert .doc, .rtf or .odt to docx first with folio_convert.")
            }
            let zip = try Data(contentsOf: url)
            guard let names = ZipArchive.paths(in: zip) else {
                throw ConvertError(.corruptInput, "\(url.lastPathComponent) isn't a valid Office file.")
            }
            let word = ext == "docx" || ext == "docm"
            let filler = RunReplacer(replacements: replacements, ignoreCase: ignoreCase, word: word)
            var counts = Dictionary(uniqueKeysWithValues: replacements.keys.map { ($0, 0) })
            var touched: [String] = []
            var entries: [ZipArchive.Entry] = []
            for name in names {
                guard let data = ZipArchive.read(name, from: zip) else {
                    throw ConvertError(.corruptInput, "Couldn't read \(name) inside \(url.lastPathComponent).")
                }
                var out = data
                if RunReplacer.isTextPart(name, word: word), let xml = String(data: data, encoding: .utf8) {
                    let (edited, partCounts) = filler.apply(xml)
                    if partCounts.values.contains(where: { $0 > 0 }) {
                        touched.append(name)
                        for (key, n) in partCounts { counts[key, default: 0] += n }
                        out = Data(edited.utf8)
                    }
                }
                entries.append(ZipArchive.Entry(path: name, data: out, stored: name == "mimetype"))
            }
            let total = counts.values.reduce(0, +)
            var structured: [String: JSONValue] = [
                "path": .string(url.path), "counts": .object(counts.mapValues { .int(Int64($0)) }), "total": .int(Int64(total)),
                "unmatched": .array(counts.filter { $0.value == 0 }.keys.sorted().map { .string($0) }),
                "parts": .array(touched.map { .string($0) }), "dry_run": .bool(dryRun),
            ]
            if !dryRun {
                let destination = try copyDestination(output, for: url, suffix: " filled", context: context)
                try writeNew(ZipArchive.archive(entries), to: destination)
                structured["output"] = .string(destination.path)
            }
            return done(structured, text: "\(total) replacements in \(touched.count) parts", start: start)
        } catch {
            return .failure(Engine.wrap(error))
        }
    }
}

/// Replaces text across the `<w:t>` (Word) or `<a:t>` (PowerPoint) runs of each paragraph.
nonisolated struct RunReplacer: Sendable {
    let keys: [(find: String, replace: String)]
    let ignoreCase: Bool
    let word: Bool

    init(replacements: [String: String], ignoreCase: Bool, word: Bool) {
        // Longest first, so "{{name_full}}" wins over "{{name".
        keys = replacements.map { ($0.key, $0.value) }.sorted {
            $0.find.count != $1.find.count ? $0.find.count > $1.find.count : $0.find < $1.find
        }
        self.ignoreCase = ignoreCase
        self.word = word
    }

    static func isTextPart(_ name: String, word: Bool) -> Bool {
        guard name.hasSuffix(".xml") else { return false }
        if word {
            let file = (name as NSString).lastPathComponent
            return name.hasPrefix("word/")
                && ["document", "header", "footer", "footnotes", "endnotes", "comments"].contains { file.hasPrefix($0) }
        }
        return name.hasPrefix("ppt/slides/slide") || name.hasPrefix("ppt/notesSlides/") || name.hasPrefix("ppt/slideLayouts/")
            || name.hasPrefix("ppt/slideMasters/")
    }

    /// One text node: the range of its content in the XML and its decoded text.
    struct Node {
        var open: Range<String.Index>
        var content: Range<String.Index>
        var text: String
        var paragraph: Int
    }

    /// Returns the edited XML and the count per key.
    func apply(_ xml: String) -> (String, [String: Int]) {
        var counts: [String: Int] = [:]
        var nodes = scan(xml)
        guard !nodes.isEmpty else { return (xml, counts) }
        var changed = Set<Int>()
        var i = 0
        while i < nodes.count {
            var j = i
            while j + 1 < nodes.count, nodes[j + 1].paragraph == nodes[i].paragraph { j += 1 }
            replace(in: &nodes, i...j, counts: &counts, changed: &changed)
            i = j + 1
        }
        guard !changed.isEmpty else { return (xml, counts) }
        var out = ""
        out.reserveCapacity(xml.utf8.count + 64)
        var cursor = xml.startIndex
        for index in changed.sorted() {
            let node = nodes[index]
            let tag = xml[node.open]
            out += xml[cursor..<node.open.lowerBound]
            // Leading or trailing spaces vanish without xml:space="preserve".
            out += tag.contains("xml:space") ? tag : tag.dropLast() + " xml:space=\"preserve\">"
            out += Self.escape(node.text)
            cursor = node.content.upperBound
        }
        out += xml[cursor...]
        return (out, counts)
    }

    /// Replaces matches within one paragraph's nodes. A match spanning several nodes puts the
    /// whole replacement in the first and removes the matched text from the rest.
    private func replace(in nodes: inout [Node], _ span: ClosedRange<Int>, counts: inout [String: Int], changed: inout Set<Int>) {
        for (find, replacement) in keys {
            var searchFrom = 0
            while true {
                let joined = span.map { nodes[$0].text }.joined()
                let haystack = Array(joined)
                let needle = Array(find)
                guard let at = Self.firstIndex(of: needle, in: haystack, from: searchFrom, ignoreCase: ignoreCase) else { break }
                counts[find, default: 0] += 1
                // Map [at, at+count) onto nodes.
                var offset = 0
                var remainingStart = at
                var remainingLength = needle.count
                var first = true
                for index in span {
                    var chars = Array(nodes[index].text)
                    let nodeStart = offset
                    offset += chars.count
                    guard remainingLength > 0, remainingStart < offset else { continue }
                    let local = remainingStart - nodeStart
                    let take = min(remainingLength, chars.count - local)
                    chars.replaceSubrange(local..<(local + take), with: first ? Array(replacement) : [])
                    nodes[index].text = String(chars)
                    changed.insert(index)
                    first = false
                    remainingLength -= take
                    remainingStart = offset
                }
                searchFrom = at + replacement.count
            }
        }
    }

    static func firstIndex(of needle: [Character], in haystack: [Character], from: Int, ignoreCase: Bool) -> Int? {
        guard !needle.isEmpty, haystack.count >= needle.count, from <= haystack.count - needle.count else { return nil }
        func same(_ a: Character, _ b: Character) -> Bool { ignoreCase ? a.lowercased() == b.lowercased() : a == b }
        outer: for start in from...(haystack.count - needle.count) {
            for k in 0..<needle.count where !same(haystack[start + k], needle[k]) { continue outer }
            return start
        }
        return nil
    }

    /// Finds every text node, numbering paragraphs so a match never crosses one.
    func scan(_ xml: String) -> [Node] {
        let ns = word ? "w" : "a"
        let textOpen = "<\(ns):t"
        let textClose = "</\(ns):t>"
        let paragraphOpen = "<\(ns):p"
        let paragraphClose = "</\(ns):p>"
        var nodes: [Node] = []
        var paragraph = 0
        var cursor = xml.startIndex
        while let lt = xml[cursor...].firstIndex(of: "<") {
            let rest = xml[lt...]
            if rest.hasPrefix(paragraphClose) || Self.isTag(rest, paragraphOpen) {
                paragraph += 1
            } else if Self.isTag(rest, textOpen), let gt = rest.firstIndex(of: ">") {
                if xml[xml.index(before: gt)] == "/" {  // <w:t/>
                    cursor = xml.index(after: gt)
                    continue
                }
                let contentStart = xml.index(after: gt)
                guard let close = xml[contentStart...].range(of: textClose) else { break }
                let content = contentStart..<close.lowerBound
                nodes.append(Node(open: lt..<contentStart, content: content, text: Self.unescape(xml[content]), paragraph: paragraph))
                cursor = close.upperBound
                continue
            }
            cursor = xml.index(after: lt)
        }
        return nodes
    }

    /// `<w:p>` or `<w:p attr…>`, not `<w:pPr>`.
    static func isTag(_ text: Substring, _ name: String) -> Bool {
        guard text.hasPrefix(name) else { return false }
        let after = text.dropFirst(name.count).first
        return after == ">" || after == " " || after == "/"
    }

    static func escape(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
    }

    static func unescape(_ text: Substring) -> String {
        guard text.contains("&") else { return String(text) }
        var out = ""
        var rest = text[...]
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            guard let semi = rest[amp...].firstIndex(of: ";") else { return out + rest[amp...] }
            let entity = rest[rest.index(after: amp)..<semi]
            switch entity {
            case "amp": out += "&"
            case "lt": out += "<"
            case "gt": out += ">"
            case "quot": out += "\""
            case "apos": out += "'"
            default:
                let hex = entity.hasPrefix("#x") || entity.hasPrefix("#X")
                let digits = entity.dropFirst(hex ? 2 : 1)
                if entity.hasPrefix("#"), let code = UInt32(digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) {
                    out.unicodeScalars.append(scalar)
                } else {
                    out += rest[amp...semi]
                }
            }
            rest = rest[rest.index(after: semi)...]
        }
        return out + rest
    }
}
