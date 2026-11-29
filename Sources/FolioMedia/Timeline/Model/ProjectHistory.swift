import FolioKit
import Foundation

/// The action log and the named snapshots kept beside a project, in
/// `<name>.folio-video-history/`: one file per recorded state plus `index.json`.
///
/// Every agent edit saves the project as it was *before* the edit under an action id, so
/// "undo action a7" is putting that file back. Like the editor's shared undo stack, undoing
/// an earlier action also takes the actions after it with it (their effects sit on top of
/// it); the undo is itself recorded, so it can be undone too. Snapshots are named copies
/// the project can return to. Nothing here is ever written inside another folder.
nonisolated struct ProjectHistory: Sendable {
    struct Action: Codable, Equatable, Sendable {
        var id: String
        /// Seconds since 1970.
        var time: Double
        var summary: String
        /// The state before this action, relative to the history folder.
        var file: String
    }

    struct Snapshot: Codable, Equatable, Sendable {
        var name: String
        var time: Double
        var note: String?
        var file: String
    }

    struct Index: Codable, Equatable, Sendable {
        var next = 1
        var actions: [Action] = []
        var snapshots: [Snapshot] = []
    }

    /// Older actions beyond this are forgotten (their files are deleted).
    static let limit = 200
    static let folderExtension = "folio-video-history"

    let folder: URL

    init(project: URL) {
        folder = project.deletingPathExtension().appendingPathExtension(Self.folderExtension)
    }

    private var indexURL: URL { folder.appending(path: "index.json") }

    func load() -> Index {
        guard let data = try? Data(contentsOf: indexURL), let index = try? JSONDecoder().decode(Index.self, from: data) else { return Index() }
        return index
    }

    private func save(_ index: Index) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(index).write(to: indexURL, options: .atomic)
    }

    private func write(_ data: Data, as file: String) throws {
        let url = folder.appending(path: file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    func read(_ file: String) throws -> Data {
        guard let data = FileManager.default.contents(atPath: folder.appending(path: file).path(percentEncoded: false)) else {
            throw FolioError("The history file \(file) is missing.")
        }
        return data
    }

    // MARK: Actions

    /// Records an action whose effect starts from `before` (the project's JSON as saved).
    @discardableResult
    func record(before: Data, summary: String, at date: Date = Date()) throws -> Action {
        var index = load()
        let id = "a\(index.next)"
        index.next += 1
        let action = Action(id: id, time: date.timeIntervalSince1970, summary: summary, file: "actions/\(id).folio-video")
        try write(before, as: action.file)
        index.actions.append(action)
        for old in index.actions.dropLast(Self.limit) { try? FileManager.default.removeItem(at: folder.appending(path: old.file)) }
        index.actions = Array(index.actions.suffix(Self.limit))
        try save(index)
        return action
    }

    func action(_ id: String) throws -> Action {
        guard let action = load().actions.first(where: { $0.id == id }) else {
            throw FolioError("No action “\(id)” in this project's history (it may be older than the last \(Self.limit)). List them with folio_video_history.")
        }
        return action
    }

    /// Forgets `id` and every later action, once the project has been put back to before `id`.
    /// Returns the ids dropped, oldest first.
    @discardableResult
    func dropActions(from id: String) throws -> [String] {
        var index = load()
        guard let i = index.actions.firstIndex(where: { $0.id == id }) else { return [] }
        let dropped = index.actions[i...]
        for action in dropped { try? FileManager.default.removeItem(at: folder.appending(path: action.file)) }
        index.actions.removeSubrange(i...)
        try save(index)
        return dropped.map(\.id)
    }

    // MARK: Snapshots

    /// Saves (or replaces) the snapshot called `name`.
    func saveSnapshot(_ name: String, project: Data, note: String?, at date: Date = Date()) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw FolioError("A snapshot needs a name.") }
        var index = load()
        let slug = String(name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(40))
        let file = "snapshots/\(slug)-\(UUID().uuidString.prefix(8)).folio-video"
        if let old = index.snapshots.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            try? FileManager.default.removeItem(at: folder.appending(path: old.file))
            index.snapshots.removeAll { $0 == old }
        }
        try write(project, as: file)
        index.snapshots.append(Snapshot(name: name, time: date.timeIntervalSince1970, note: note, file: file))
        try save(index)
    }

    func snapshot(_ name: String) throws -> Snapshot {
        guard let s = load().snapshots.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            let known = load().snapshots.map(\.name)
            throw FolioError("No snapshot “\(name)”. \(known.isEmpty ? "There are none yet." : "Snapshots: \(known.joined(separator: ", ")).")")
        }
        return s
    }

    func deleteSnapshot(_ name: String) throws {
        let s = try snapshot(name)
        var index = load()
        index.snapshots.removeAll { $0 == s }
        try? FileManager.default.removeItem(at: folder.appending(path: s.file))
        try save(index)
    }

    /// "append, effect ×2, transition": what an op list did, for the log.
    static func summary(ofOps ops: [[String: Any]]) -> String {
        var counts: [(String, Int)] = []
        for name in ops.compactMap({ $0["op"] as? String }) {
            if let i = counts.firstIndex(where: { $0.0 == name }) { counts[i].1 += 1 } else { counts.append((name, 1)) }
        }
        return counts.map { $1 > 1 ? "\($0) ×\($1)" : $0 }.joined(separator: ", ")
    }
}
