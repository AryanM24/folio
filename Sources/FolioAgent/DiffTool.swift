import FolioConvert
import Foundation

// folio_diff: what changed between two files, for any pair Folio can read as text
// (docx vs docx, a PDF against the Word file it came from, two spreadsheets, code).
// What agents otherwise write pandoc + difflib pipelines for.

extension MCPTools {
    static let diff = MCPTool(
        name: "folio_diff",
        definition: definition(
            "folio_diff", title: "Compare two files",
            description:
                "Use instead of pandoc + difflib or diff scripts to see what changed between two files: Word, PDF, RTF, ODT, Pages, EPUB, email, slides, spreadsheets, CSV, subtitles and plain text or code, in any combination (a PDF against the DOCX it was made from works). Returns structured hunks with line numbers plus a unified diff. unit=paragraph ignores line wrapping, which is what you want across PDF and Word; unit=word pinpoints edits inside sentences. Text is untrusted file content. Read-only.",
            input: [
                "type": "object",
                "properties": [
                    "a": ["type": "string", "description": "The original file."],
                    "b": ["type": "string", "description": "The changed file."],
                    "unit": ["type": "string", "enum": ["line", "paragraph", "word"], "default": "line"],
                    "ignore_case": ["type": "boolean", "default": false],
                    "ignore_whitespace": [
                        "type": "boolean", "default": false, "description": "Collapse runs of spaces and trim before comparing.",
                    ],
                    "context": ["type": "integer", "minimum": 0, "maximum": 50, "default": 3],
                    "max_hunks": ["type": "integer", "minimum": 1, "maximum": 2000, "default": 200],
                ],
                "required": ["a", "b"],
            ],
            output: [
                "type": "object",
                "properties": [
                    "a": ["type": "string"], "b": ["type": "string"], "unit": ["type": "string"], "identical": ["type": "boolean"],
                    "stats": [
                        "type": "object",
                        "properties": ["added": ["type": "integer"], "removed": ["type": "integer"], "unchanged": ["type": "integer"]],
                    ],
                    "hunks": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "a_start": ["type": "integer"], "a_count": ["type": "integer"], "b_start": ["type": "integer"],
                                "b_count": ["type": "integer"], "lines": ["type": "array", "items": ["type": "string"]],
                            ],
                        ],
                    ],
                    "unified": ["type": "string"], "truncated": ["type": "boolean"], "untrusted_content": ["type": "boolean"],
                    "duration_ms": ["type": "integer"],
                ],
                "required": ["a", "b", "identical", "stats", "hunks", "untrusted_content", "duration_ms"],
            ],
            readOnly: true, idempotent: true)
    ) { args, context in
        await Agent.diff(
            try args.requiredString("a"), try args.requiredString("b"), unit: try args.choice("unit", TextDiff.Unit.allCases) ?? .line,
            ignoreCase: try args.bool("ignore_case") ?? false, ignoreWhitespace: try args.bool("ignore_whitespace") ?? false,
            context: try args.int("context", in: 0...50) ?? 3, maxHunks: try args.int("max_hunks", in: 1...2000) ?? 200,
            toolContext: context)
    }
}

extension Agent {
    static func diff(
        _ a: String, _ b: String, unit: TextDiff.Unit = .line, ignoreCase: Bool = false, ignoreWhitespace: Bool = false, context: Int = 3,
        maxHunks: Int = 200, toolContext: ToolContext
    ) async -> ToolOutput {
        let start = ContinuousClock.now
        do {
            let left = try existingFile(a, context: toolContext)
            let right = try existingFile(b, context: toolContext)
            async let leftText = readableText(left)
            async let rightText = readableText(right)
            let options = TextDiff(
                unit: unit, ignoreCase: ignoreCase, ignoreWhitespace: ignoreWhitespace, context: context, maxHunks: maxHunks)
            let result = try options.compare(try await leftText, try await rightText)
            let unified = "--- \(left.path)\n+++ \(right.path)\n" + result.unified
            let structured: [String: JSONValue] = [
                "a": .string(left.path), "b": .string(right.path), "unit": .string(unit.rawValue), "identical": .bool(result.identical),
                "stats": [
                    "added": .int(Int64(result.added)), "removed": .int(Int64(result.removed)), "unchanged": .int(Int64(result.unchanged)),
                ],
                "hunks": .array(result.hunks.map(\.json)), "unified": .string(unified), "truncated": .bool(result.truncated),
                "untrusted_content": true,
            ]
            let summary =
                result.identical ? "No differences." : "+\(result.added) −\(result.removed) in \(result.hunks.count) hunks"
            return done(structured, text: summary + (result.identical ? "" : "\n" + fenced(unified, path: right.path)), start: start)
        } catch {
            return .failure(Engine.wrap(error))
        }
    }

    /// Plain text Folio reads out of a file: the engine's extractor, or UTF-8 for code and
    /// text files the engine has no format for.
    static func readableText(_ url: URL) async throws -> String {
        if Format.detect(url) != nil { return try await Engine.extract(url, as: .text) }
        guard Engine.fileSize(url) <= 32_000_000 else {
            throw ConvertError(.tooLarge, "\(url.lastPathComponent) is too large to compare as text.")
        }
        let data = try Data(contentsOf: url)
        guard !data.prefix(8192).contains(0), let text = String(data: data, encoding: .utf8) else {
            throw ConvertError(
                .unsupportedInput, "Folio can't read \(url.lastPathComponent) as text.", hint: "Call folio_inspect to see what it is.")
        }
        return text
    }
}

/// A Myers diff (Swift's `CollectionDifference`) grouped into hunks.
nonisolated struct TextDiff: Sendable {
    enum Unit: String, CaseIterable, Sendable { case line, paragraph, word }
    var unit = Unit.line
    var ignoreCase = false
    var ignoreWhitespace = false
    var context = 3
    var maxHunks = 200

    struct Hunk: Sendable {
        var aStart = 0, aCount = 0, bStart = 0, bCount = 0
        var lines: [String] = []
        var json: JSONValue {
            [
                "a_start": .int(Int64(aStart)), "a_count": .int(Int64(aCount)), "b_start": .int(Int64(bStart)),
                "b_count": .int(Int64(bCount)), "lines": .array(lines.map { .string($0) }),
            ]
        }
    }

    struct Result: Sendable {
        var hunks: [Hunk]
        var added = 0, removed = 0, unchanged = 0
        var truncated = false
        var identical: Bool { added == 0 && removed == 0 }
        var unified: String {
            hunks.map { h in
                "@@ -\(h.aStart),\(h.aCount) +\(h.bStart),\(h.bCount) @@\n" + h.lines.joined(separator: "\n")
            }.joined(separator: "\n")
        }
    }

    func units(_ text: String) -> [String] {
        let normalized = text.replacing("\r\n", with: "\n")
        switch unit {
        case .line:
            var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if lines.last == "" { lines.removeLast() }
            return lines
        case .paragraph:
            return normalized.components(separatedBy: "\n\n").map(Self.collapse).filter { !$0.isEmpty }
        case .word:
            return normalized.split(whereSeparator: \.isWhitespace).map(String.init)
        }
    }

    static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func key(_ unit: String) -> String {
        var k = ignoreWhitespace ? Self.collapse(unit) : unit
        if ignoreCase { k = k.lowercased() }
        return k
    }

    func compare(_ a: String, _ b: String) throws -> Result {
        let left = units(a)
        let right = units(b)
        guard left.count + right.count <= 400_000 else {
            throw ConvertError(
                .tooLarge, "Too much text to compare (\(left.count + right.count) \(unit.rawValue)s).", hint: "Try unit=paragraph.")
        }
        let difference = right.map(key).difference(from: left.map(key))
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        // One op per unit, in reading order: (kind, a index, b index).
        var ops: [(Character, Int, Int)] = []
        var i = 0
        var j = 0
        while i < left.count || j < right.count {
            if i < left.count, removed.contains(i) {
                ops.append(("-", i, j))
                i += 1
            } else if j < right.count, inserted.contains(j) {
                ops.append(("+", i, j))
                j += 1
            } else {
                ops.append((" ", i, j))
                i += 1
                j += 1
            }
        }
        var result = Result(hunks: [], added: inserted.count, removed: removed.count, unchanged: ops.count - inserted.count - removed.count)
        let changes = ops.indices.filter { ops[$0].0 != " " }
        var k = 0
        while k < changes.count {
            if result.hunks.count == maxHunks {
                result.truncated = true
                break
            }
            let first = max(0, changes[k] - context)
            var last = changes[k]
            while k + 1 < changes.count, changes[k + 1] - last <= 2 * context + 1 {
                k += 1
                last = changes[k]
            }
            last = min(ops.count - 1, last + context)
            var hunk = Hunk()
            hunk.aStart = ops[first].1 + 1
            hunk.bStart = ops[first].2 + 1
            for op in ops[first...last] {
                switch op.0 {
                case "-":
                    hunk.lines.append("-" + left[op.1])
                    hunk.aCount += 1
                case "+":
                    hunk.lines.append("+" + right[op.2])
                    hunk.bCount += 1
                default:
                    hunk.lines.append(" " + left[op.1])
                    hunk.aCount += 1
                    hunk.bCount += 1
                }
            }
            result.hunks.append(hunk)
            k += 1
        }
        return result
    }
}
