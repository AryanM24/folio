import FolioKit
public import Foundation

/// The action log and named snapshots of a project (`ProjectHistory`): what agents use to
/// save a state, list what was done, and take back an action by its id.
public nonisolated extension VideoAgent {
    /// The folder a project's history is kept in, beside it.
    static func historyFolder(for project: URL) -> URL { ProjectHistory(project: project).folder }

    /// `action`: `list` (default), `save` (a snapshot called `name`, with an optional `note`),
    /// `restore` (a snapshot by `name`), `undo` (the action `id`, or the latest) or `delete`
    /// (a snapshot). Restoring and undoing are recorded as actions too, so they can be undone.
    static func history(_ project: URL, request: Data) async throws -> Data {
        let args = try AgentArgs.parse(request)
        try args.only(["action", "name", "note", "id"])
        let history = ProjectHistory(project: project)
        try history.checkFolder()
        let action = try args.string("action") ?? "list"
        var out: [String: Any] = [:]
        switch action {
        case "list": break
        case "save":
            let p = try load(project)
            try history.saveSnapshot(try args.requiredString("name"), project: try ProjectFile.encode(p), note: try args.string("note"))
            out["saved"] = try args.requiredString("name")
        case "restore":
            let snapshot = try history.snapshot(try args.requiredString("name"))
            let saved = try ProjectFile.decode(try history.read(snapshot.file))
            let before = try ProjectFile.encode(try load(project))
            let recorded = try history.record(before: before, summary: "restore snapshot “\(snapshot.name)”")
            try save(saved, to: project)
            out["restored"] = snapshot.name
            out["action_id"] = recorded.id
        case "undo":
            let log = history.load().actions
            guard let latest = log.last else { throw FolioError("There's nothing to undo.") }
            let target = try args.string("id").map(history.action) ?? latest
            let restored = try ProjectFile.decode(try history.read(target.file))
            let before = try ProjectFile.encode(try load(project))
            let dropped = try history.dropActions(from: target.id)
            let recorded = try history.record(before: before, summary: "undo \(dropped.joined(separator: ", "))")
            try save(restored, to: project)
            out["reverted"] = dropped
            out["action_id"] = recorded.id
            out["note"] =
                dropped.count > 1
                ? "Actions made after \(target.id) sat on top of it, so they were reverted with it. Undo \(recorded.id) to bring all of it back."
                : "Undo \(recorded.id) to bring it back."
        case "delete":
            try history.deleteSnapshot(try args.requiredString("name"))
            out["deleted"] = try args.requiredString("name")
        default:
            throw args.fail("“action” is list, save, restore, undo or delete.")
        }
        let index = history.load()
        let iso = ISO8601DateFormatter()
        out["actions"] = index.actions.reversed().map { a in
            ["id": a.id, "time": iso.string(from: Date(timeIntervalSince1970: a.time)), "summary": a.summary] as [String: Any]
        }
        out["snapshots"] = index.snapshots.map { s in
            var o: [String: Any] = ["name": s.name, "time": iso.string(from: Date(timeIntervalSince1970: s.time))]
            if let note = s.note { o["note"] = note }
            return o
        }
        out["folder"] = history.folder.path(percentEncoded: false)
        out["project"] = project.path(percentEncoded: false)
        return try encode(out)
    }
}
