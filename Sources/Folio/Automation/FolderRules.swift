import FolioKit
import Foundation
import UniformTypeIdentifiers

// Watched-folder rules (Hazel-lite): the model, the matcher and the JSON store. Pure and
// nonisolated, so Tests/FolioTests covers them without a UI or a running watcher.

/// "When a file in this folder matches every condition, do these actions."
nonisolated struct FolderRule: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name = "New rule"
    var folder: String
    var includeSubfolders = false
    var enabled = true
    var conditions: [RuleCondition] = []
    var actions: [RuleAction] = []

    var folderURL: URL { URL(fileURLWithPath: folder, isDirectory: true) }
}

nonisolated struct RuleCondition: Codable, Hashable, Sendable, Identifiable {
    enum Field: String, Codable, CaseIterable, Sendable {
        /// `image`, `movie`, `audio`, `pdf`, `text`, `archive`, or any UTType identifier.
        case kind
        /// Comma-separated, without dots: `png, jpg`.
        case `extension`
        /// Shell-style: `Invoice *.pdf`, ignoring case.
        case name
        case largerThanMB, smallerThanMB
        /// By last modified date.
        case olderThanDays
        /// A Finder tag the file has.
        case tag

        var title: String {
            switch self {
            case .kind: "Kind is"
            case .extension: "Extension is"
            case .name: "Name matches"
            case .largerThanMB: "Larger than (MB)"
            case .smallerThanMB: "Smaller than (MB)"
            case .olderThanDays: "Older than (days)"
            case .tag: "Has tag"
            }
        }
    }

    var id = UUID()
    var field: Field
    var value: String
}

nonisolated struct RuleAction: Codable, Hashable, Sendable, Identifiable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        /// Run a catalog tool; `value` is its id, `options` its choices. Outputs land next to the file.
        case tool
        /// Move into the folder at `value`, under a free name.
        case move
        /// Add the Finder tag `value`.
        case tag
        /// Move to the Trash (never delete).
        case trash

        var title: String {
            switch self {
            case .tool: "Run tool"
            case .move: "Move to folder"
            case .tag: "Add tag"
            case .trash: "Move to Trash"
            }
        }
    }

    var id = UUID()
    var kind: Kind
    var value = ""
    var options: [String: String] = [:]

    /// The options worth saving in Rules.json: known, not a secret (passwords never go in
    /// the file), and not the tool's default, so a rule follows a changed default.
    static func storedOptions(_ values: [String: String], for tool: FolioTool) -> [String: String] {
        var stored: [String: String] = [:]
        for option in tool.options where option.kind != .secret {
            if let value = values[option.id], value != option.defaultValue { stored[option.id] = value }
        }
        return stored
    }
}

/// What the conditions look at, read once per file.
nonisolated struct RuleFile: Sendable, Equatable {
    var url: URL
    var size: Int64
    var modified: Date
    var tags: [String]
    var isDirectory = false

    /// `nil` when the file is gone or can't be read.
    static func read(_ url: URL) -> RuleFile? {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .tagNamesKey, .isDirectoryKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
        return RuleFile(
            url: url, size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate ?? .distantPast,
            tags: values.tagNames ?? [], isDirectory: values.isDirectory ?? false)
    }
}

nonisolated enum RuleMatcher {
    /// Every condition must hold. A rule with no conditions matches every file, which the
    /// editor warns about. Folders and hidden or partial files never match.
    static func matches(_ rule: FolderRule, _ file: RuleFile, now: Date = Date()) -> Bool {
        let name = file.url.lastPathComponent
        guard !file.isDirectory, !name.hasPrefix("."), !partialExtensions.contains(file.url.pathExtension.lowercased()) else {
            return false
        }
        return rule.conditions.allSatisfy { holds($0, file, now: now) }
    }

    /// Downloads and copies in progress.
    static let partialExtensions: Set<String> = ["download", "crdownload", "part", "partial", "tmp"]

    static func holds(_ condition: RuleCondition, _ file: RuleFile, now: Date) -> Bool {
        let value = condition.value.trimmingCharacters(in: .whitespaces)
        switch condition.field {
        case .kind:
            guard let type = UTType(filenameExtension: file.url.pathExtension) else { return false }
            let wanted: UTType? =
                switch value.lowercased() {
                case "image": .image
                case "movie", "video": .movie
                case "audio", "sound": .audio
                case "pdf": .pdf
                case "text": .text
                case "archive": .archive
                case "document": .content
                default: UTType(value)
                }
            return wanted.map { type.conforms(to: $0) } ?? false
        case .extension:
            let list = value.lowercased().split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: ["."])
            }
            return list.contains(file.url.pathExtension.lowercased())
        case .name:
            return glob(value, matches: file.url.lastPathComponent)
        case .largerThanMB:
            return Double(value).map { Double(file.size) > $0 * 1_000_000 } ?? false
        case .smallerThanMB:
            return Double(value).map { Double(file.size) < $0 * 1_000_000 } ?? false
        case .olderThanDays:
            return Double(value).map { now.timeIntervalSince(file.modified) > $0 * 86_400 } ?? false
        case .tag:
            return file.tags.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
        }
    }

    /// `*` and `?` wildcards, ignoring case, matched against the whole name.
    static func glob(_ pattern: String, matches name: String) -> Bool {
        fnmatch(pattern, name, FNM_CASEFOLD) == 0
    }
}

/// The rules, as JSON in Application Support: readable, diffable, easy to back up.
nonisolated struct RuleStore: Sendable {
    let url: URL

    static var standard: RuleStore {
        if let path = ProcessInfo.processInfo.environment["FOLIO_RULES_FILE"] { return RuleStore(url: URL(fileURLWithPath: path)) }
        let support =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return RuleStore(url: support.appending(path: "Folio/Rules.json"))
    }

    private struct File: Codable {
        var version = 1
        var rules: [FolderRule]
    }

    /// An unreadable file gives no rules, but is copied aside first ("Rules.json.unreadable")
    /// so the next ``save`` can't lose what was in it.
    func load() -> [FolderRule] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else {
            let aside = url.appendingPathExtension("unreadable")
            if !FileManager.default.fileExists(atPath: aside.path) { try? data.write(to: aside, options: .withoutOverwriting) }
            return []
        }
        return file.rules
    }

    func save(_ rules: [FolderRule]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(File(rules: rules)).write(to: url, options: .atomic)
    }
}
