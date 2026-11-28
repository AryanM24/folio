import AVFoundation
import FolioConvert
public import Foundation
import ImageIO
import UniformTypeIdentifiers

/// How a batch rename builds each new name. Shared by the workspace's rename sheet and the
/// `folio_rename` agent tool, so the preview a person sees is the plan an agent gets.
///
/// `template` makes the new base name; the extension is always kept. Tokens:
/// `{name}` (the old base name, after find and replace), `{ext}`, `{n}` or `{n:3}` (a counter,
/// zero-padded to 3), `{parent}` (the folder's name), `{created}`, `{modified}`, `{captured}`
/// (EXIF capture date, else created) and `{today}`, each with an optional date format such as
/// `{created:yyyyMMdd}`, plus `{pages}` (PDFs) and `{duration}` (audio and video, "1m05s").
public nonisolated struct RenameRule: Codable, Sendable, Hashable {
    public var template = "{name}"
    /// Applied to the old base name before the template.
    public var find = ""
    public var replace = ""
    /// `find` is a regular expression and `replace` may use `$1`.
    public var regex = false
    public var start = 1

    public init(template: String = "{name}", find: String = "", replace: String = "", regex: Bool = false, start: Int = 1) {
        self.template = template
        self.find = find
        self.replace = replace
        self.regex = regex
        self.start = start
    }

    public static let tokens = ["name", "ext", "n", "parent", "created", "modified", "captured", "today", "pages", "duration"]

    /// The tokens the template uses, so facts that cost a file read are only loaded when needed.
    var usedTokens: Set<String> {
        var found = Set<String>()
        var rest = template[...]
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            let body = rest[rest.index(after: open)..<close]
            found.insert(String(body.split(separator: ":", maxSplits: 1).first ?? ""))
            rest = rest[rest.index(after: close)...]
        }
        return found
    }
}

/// What the date, page and duration tokens read from a file.
public nonisolated struct RenameFacts: Sendable, Equatable {
    public var created: Date?
    public var modified: Date?
    public var captured: Date?
    public var pages: Int?
    public var duration: Double?

    public init(created: Date? = nil, modified: Date? = nil, captured: Date? = nil, pages: Int? = nil, duration: Double? = nil) {
        self.created = created
        self.modified = modified
        self.captured = captured
        self.pages = pages
        self.duration = duration
    }

    /// Reads only what `tokens` need. ImageIO and PDF reads block, so they run on a GCD
    /// thread rather than the shared Swift concurrency pool.
    public static func load(_ url: URL, tokens: Set<String>) async -> RenameFacts {
        let type = UTType(filenameExtension: url.pathExtension)
        var facts: RenameFacts = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var facts = RenameFacts()
                let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                facts.created = values?.creationDate
                facts.modified = values?.contentModificationDate
                if tokens.contains("captured"), type?.conforms(to: .image) == true { facts.captured = captureDate(url) }
                if tokens.contains("pages"), type?.conforms(to: .pdf) == true {
                    facts.pages = CGPDFDocument(url as CFURL)?.numberOfPages
                }
                continuation.resume(returning: facts)
            }
        }
        if tokens.contains("duration"), type?.conforms(to: .audiovisualContent) == true,
            let duration = try? await AVURLAsset(url: url).load(.duration), duration.isNumeric
        {
            facts.duration = duration.seconds
        }
        return facts
    }

    private static func captureDate(_ url: URL) -> Date? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
            let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return parser.date(from: text)
    }
}

/// One file in a rename plan.
public nonisolated struct RenameItem: Sendable, Equatable, Identifiable {
    public enum Status: String, Sendable {
        /// Will be (or was) renamed.
        case rename
        /// The new name is the old one.
        case unchanged
        /// Another file has, or would get, this name. Never overwritten: skipped.
        case conflict
        /// Not a usable name (empty, "/", ":", a leading dot, too long, a bad pattern).
        case invalid
    }

    public var from: URL
    public var to: URL
    public var status: Status
    public var reason: String?
    public var id: URL { from }
}

/// Plans and applies batch renames. Planning touches nothing; applying only moves a file to a
/// name that's free in the same folder, so nothing is ever overwritten or deleted.
public nonisolated enum BatchRename {
    /// The new file name (with extension) for the `index`th file, or a plain-language error.
    public static func newName(
        for url: URL, index: Int, rule: RenameRule, facts: RenameFacts, suggestion: String? = nil, now: Date = Date()
    ) throws -> String {
        let ext = url.pathExtension
        var base = suggestion ?? url.deletingPathExtension().lastPathComponent
        if !rule.find.isEmpty {
            if rule.regex {
                let pattern: NSRegularExpression
                do { pattern = try NSRegularExpression(pattern: rule.find) } catch { throw RenameError("The pattern isn't valid.") }
                base = pattern.stringByReplacingMatches(
                    in: base, range: NSRange(base.startIndex..., in: base), withTemplate: rule.replace)
            } else {
                base = base.replacingOccurrences(of: rule.find, with: rule.replace, options: .caseInsensitive)
            }
        }
        var out = ""
        var rest = rule.template[...]
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else { throw RenameError("A “{” has no closing “}”.") }
            let body = rest[rest.index(after: open)..<close]
            let parts = body.split(separator: ":", maxSplits: 1).map(String.init)
            let token = parts.first ?? ""
            let argument = parts.count > 1 ? parts[1] : nil
            out += try value(token, argument, url: url, base: base, ext: ext, index: index, rule: rule, facts: facts, now: now)
            rest = rest[rest.index(after: close)...]
        }
        out += rest
        let name = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw RenameError("The new name is empty.") }
        guard !name.hasPrefix(".") else { throw RenameError("Names can't start with a dot.") }
        guard !name.contains("/"), !name.contains(":") else { throw RenameError("Names can't contain “/” or “:”.") }
        let full = ext.isEmpty ? name : "\(name).\(ext)"
        guard full.utf8.count <= 255 else { throw RenameError("The new name is too long.") }
        return full
    }

    private static func value(
        _ token: String, _ argument: String?, url: URL, base: String, ext: String, index: Int, rule: RenameRule, facts: RenameFacts,
        now: Date
    ) throws -> String {
        func date(_ date: Date?) -> String {
            guard let date else { return "" }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = argument ?? "yyyy-MM-dd"
            return formatter.string(from: date)
        }
        switch token {
        case "name": return base
        case "ext": return ext
        case "n", "counter":
            let width = argument.flatMap(Int.init) ?? 1
            let number = rule.start + index
            let digits = String(abs(number))
            return (number < 0 ? "-" : "") + String(repeating: "0", count: max(0, min(width, 12) - digits.count)) + digits
        case "parent": return url.deletingLastPathComponent().lastPathComponent
        case "created": return date(facts.created)
        case "modified": return date(facts.modified)
        case "captured": return date(facts.captured ?? facts.created)
        case "today": return date(now)
        case "pages": return facts.pages.map(String.init) ?? ""
        case "duration": return facts.duration.map(durationText) ?? ""
        default: throw RenameError("“{\(token)}” isn't a token. Use \(RenameRule.tokens.map { "{\($0)}" }.joined(separator: " ")).")
        }
    }

    /// "45s", "1m05s", "1h02m05s": no colons, which Finder shows as slashes.
    static func durationText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        if h > 0 { return "\(h)h" + String(format: "%02dm%02ds", m, s) }
        if m > 0 { return "\(m)m" + String(format: "%02ds", s) }
        return "\(s)s"
    }

    /// The plan for `urls`, in order. `exists` is the disk check (injected for tests).
    /// Names are compared ignoring case, as the Mac's default volumes do.
    public static func plan(
        _ urls: [URL], rule: RenameRule, facts: [URL: RenameFacts] = [:], suggestions: [URL: String] = [:], now: Date = Date(),
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    ) -> [RenameItem] {
        var claimed = Set<String>()
        let sources = Set(urls.map { $0.path(percentEncoded: false).lowercased() })
        return urls.enumerated().map { index, url in
            let name: String
            do {
                name = try newName(
                    for: url, index: index, rule: rule, facts: facts[url] ?? RenameFacts(), suggestion: suggestions[url], now: now)
            } catch {
                return RenameItem(from: url, to: url, status: .invalid, reason: (error as? RenameError)?.message)
            }
            let target = url.deletingLastPathComponent().appending(path: name)
            let key = target.path(percentEncoded: false).lowercased()
            if target.lastPathComponent == url.lastPathComponent {
                claimed.insert(key)
                return RenameItem(from: url, to: url, status: .unchanged)
            }
            let sameFile = key == url.path(percentEncoded: false).lowercased()  // a change of case only
            if !claimed.insert(key).inserted {
                return RenameItem(from: url, to: target, status: .conflict, reason: "Another file in this batch gets this name.")
            }
            if !sameFile, exists(target) || sources.contains(key) {
                return RenameItem(from: url, to: target, status: .conflict, reason: "“\(name)” already exists.")
            }
            return RenameItem(from: url, to: target, status: .rename)
        }
    }

    /// Loads the facts `rule` needs for every file, then plans: what the sheet and the tool show.
    public static func preview(_ urls: [URL], rule: RenameRule, suggestions: [URL: String] = [:]) async -> [RenameItem] {
        let tokens = rule.usedTokens
        var facts: [URL: RenameFacts] = [:]
        if !tokens.isDisjoint(with: ["created", "modified", "captured", "pages", "duration"]) {
            for url in urls { facts[url] = await RenameFacts.load(url, tokens: tokens) }
        }
        return plan(urls, rule: rule, facts: facts, suggestions: suggestions)
    }

    /// Renames every `.rename` item. Each move is checked again just before it happens and
    /// `moveItem` refuses an existing target, so a file that appeared since planning is
    /// skipped, not replaced. Returns what moved (for one Undo) and what didn't.
    public static func apply(_ items: [RenameItem]) -> (done: [(from: URL, to: URL)], failed: [(item: RenameItem, message: String)]) {
        var done: [(from: URL, to: URL)] = []
        var failed: [(item: RenameItem, message: String)] = []
        let fm = FileManager.default
        for item in items where item.status == .rename {
            let caseOnly = item.from.path(percentEncoded: false).lowercased() == item.to.path(percentEncoded: false).lowercased()
            if !caseOnly, fm.fileExists(atPath: item.to.path(percentEncoded: false)) {
                failed.append((item, "“\(item.to.lastPathComponent)” already exists."))
                continue
            }
            do {
                try fm.moveItem(at: item.from, to: item.to)
                done.append((item.from, item.to))
            } catch {
                failed.append((item, error.localizedDescription))
            }
        }
        return (done, failed)
    }
}

public nonisolated struct RenameError: Error, Sendable, Equatable {
    public let message: String
    init(_ message: String) { self.message = message }
}

// MARK: - folio_rename and `folio rename`

extension Agent {
    /// Batch rename for agents. A dry run unless `dryRun` is false; renames only inside folders
    /// the policy allows writing, never overwrites, and never moves a file to another folder.
    public static func rename(_ paths: [String], rule: RenameRule, dryRun: Bool = true, context: ToolContext) async -> ToolOutput {
        var refused: [JSONValue] = []
        var allowed: [URL] = []
        for path in paths {
            do {
                let url = try context.policy.check(path, .read)
                _ = try context.policy.check(url.deletingLastPathComponent().path, .write)
                guard FileManager.default.fileExists(atPath: url.path) else { throw ConvertError(.notFound, "No file at \(path).") }
                allowed.append(url)
            } catch {
                refused.append(["from": .string(path), "status": "failed", "error": JSONValue(encoding: Engine.wrap(error))])
            }
        }
        let plan = await BatchRename.preview(allowed, rule: rule)
        var failures: [URL: String] = [:]
        var renamed = Set<URL>()
        if !dryRun {
            let (done, failed) = BatchRename.apply(plan)
            renamed = Set(done.map(\.from))
            for (item, message) in failed { failures[item.from] = message }
        }
        var counts: [String: Int] = [:]
        var lines: [String] = []
        var entries: [JSONValue] = []
        for item in plan {
            var status = item.status.rawValue
            var reason = item.reason
            if item.status == .rename {
                if dryRun {
                    status = "planned"
                } else if renamed.contains(item.from) {
                    status = "renamed"
                } else {
                    status = "failed"
                    reason = failures[item.from]
                }
            }
            counts[status, default: 0] += 1
            let arrow = item.status == .unchanged ? "" : " → \(item.to.lastPathComponent)"
            lines.append("\(item.from.lastPathComponent)\(arrow)  \(status)\(reason.map { ": \($0)" } ?? "")")
            var entry: [String: JSONValue] = ["from": .string(item.from.path), "to": .string(item.to.path), "status": .string(status)]
            if let reason { entry["reason"] = .string(reason) }
            entries.append(.object(entry))
        }
        entries += refused
        counts["failed", default: 0] += refused.count
        let ok = (counts["renamed"] ?? 0) + (counts["planned"] ?? 0) + (counts["unchanged"] ?? 0)
        let bad = (counts["failed"] ?? 0) + (counts["conflict"] ?? 0) + (counts["invalid"] ?? 0)
        if dryRun { lines.append("Dry run: nothing was renamed. Set dry_run to false (or pass --apply) to rename.") }
        var summary: [String: JSONValue] = [:]
        for key in ["renamed", "planned", "unchanged", "conflict", "invalid", "failed"] { summary[key] = .int(Int64(counts[key] ?? 0)) }
        return ToolOutput(
            structured: ["renames": .array(entries), "summary": .object(summary), "dry_run": .bool(dryRun)],
            text: lines.joined(separator: "\n"), image: nil, isError: ok == 0 && bad > 0, ok: ok, failed: bad)
    }
}
