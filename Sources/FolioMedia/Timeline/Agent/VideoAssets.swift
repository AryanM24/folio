import FolioKit
public import Foundation

/// The shared assets folder and the skills folder, as agents use them.
public nonisolated extension VideoAgent {
    /// Where shared assets live (a user-visible folder).
    static var assetsFolder: URL { AssetLibrary.shared.root }
    /// Where saved skills live (a user-visible folder).
    static var skillsFolder: URL { SkillLibrary.shared.root }

    /// `get_assets`: the assets, filtered by `query` (in the name) or `kind` (video, audio, image, lut), paged.
    static func assets(request: Data) throws -> Data {
        let args = try AgentArgs.parse(request)
        try args.only(["query", "kind", "offset", "limit"])
        let kind = try args.string("kind")
        if let kind, !["video", "audio", "image", "lut"].contains(kind) { throw args.fail("“kind” is video, audio, image or lut.") }
        let all = try AssetLibrary.shared.list(query: try args.string("query"), kind: kind)
        let offset = max(0, try args.int("offset") ?? 0), limit = min(500, max(1, try args.int("limit") ?? 100))
        let page = all.dropFirst(offset).prefix(limit)
        var out: [String: Any] = [
            "folder": AssetLibrary.shared.root.path(percentEncoded: false), "count": all.count, "offset": offset,
            "assets": page.map { ["name": $0.name, "kind": $0.kind, "bytes": $0.bytes] as [String: Any] },
        ]
        if offset + page.count < all.count { out["next_offset"] = offset + page.count }
        return try encode(out)
    }

    /// `manage_assets`: `add` (copies a file in, optionally into a `category` and under a new `name`),
    /// `remove` (to the Trash) or `import` (puts an asset in a project's media bin).
    static func manageAssets(request: Data, project: URL?, check: @escaping PathCheck) async throws -> Data {
        let args = try AgentArgs.parse(request)
        try args.only(["action", "path", "name", "category", "asset", "folder"])
        let library = AssetLibrary.shared
        switch try args.requiredString("action") {
        case "add":
            _ = try check(library.root.path(percentEncoded: false), true)
            let source = try check(try args.requiredString("path"), false)
            let asset = try library.add(source, as: try args.string("name"), category: try args.string("category"))
            return try encode([
                "added": ["name": asset.name, "kind": asset.kind, "bytes": asset.bytes] as [String: Any],
                "folder": library.root.path(percentEncoded: false),
            ])
        case "remove":
            _ = try check(library.root.path(percentEncoded: false), true)
            let name = try args.requiredString("asset")
            try library.remove(name)
            return try encode(["removed": name, "note": "Moved to the Trash."])
        case "import":
            guard let project else { throw args.fail("“import” needs a “project”.") }
            var op: [String: Any] = ["op": "import_asset", "asset": try args.requiredString("asset")]
            if let folder = try args.string("folder") { op["folder"] = folder }
            return try await edit(project, ops: try JSONSerialization.data(withJSONObject: [op]), dryRun: false, check: check)
        default:
            throw args.fail("“action” is add, remove or import.")
        }
    }

    /// `skills`: `list` (default), `get`, `save`, `delete` and `run` (on a project).
    static func skills(request: Data, project: URL?, check: @escaping PathCheck, progress: Progress? = nil) async throws -> Data {
        let args = try AgentArgs.parse(request)
        try args.only(["action", "name", "description", "ops", "parameters", "replace", "dry_run", "values"])
        let library = SkillLibrary.shared
        func summary(_ s: Skill) -> [String: Any] {
            var o: [String: Any] = ["name": s.name, "description": s.description, "ops": s.ops.count]
            if !s.parameters.isEmpty {
                o["parameters"] = s.parameters.map { p -> [String: Any] in
                    var x: [String: Any] = ["name": p.name, "description": p.description]
                    if let d = p.defaultValue { x["default"] = d }
                    return x
                }
            }
            return o
        }
        switch try args.string("action") ?? "list" {
        case "list":
            let (skills, broken) = library.list()
            var out: [String: Any] = ["folder": library.root.path(percentEncoded: false), "skills": skills.map(summary)]
            if !broken.isEmpty { out["unreadable"] = broken.map { ["file": $0.file, "error": $0.error] } }
            return try encode(out)
        case "get":
            return try encode(try library.skill(named: try args.requiredString("name")).json)
        case "save":
            var object: [String: Any] = ["name": try args.requiredString("name"), "ops": try args.array("ops") as Any]
            if let d = try args.string("description") { object["description"] = d }
            if let p = args.values["parameters"], !(p is NSNull) { object["parameters"] = p }
            let skill = try Skill.parse(object)
            _ = try check(library.root.path(percentEncoded: false), true)
            let url = try library.save(skill, replace: try args.bool("replace") ?? false)
            return try encode(["saved": skill.name, "file": url.path(percentEncoded: false), "ops": skill.ops.count])
        case "delete":
            _ = try check(library.root.path(percentEncoded: false), true)
            let name = try args.requiredString("name")
            try library.delete(name)
            return try encode(["deleted": name, "note": "Moved to the Trash."])
        case "run":
            guard let project else { throw args.fail("“run” needs a “project”.") }
            let skill = try library.skill(named: try args.requiredString("name"))
            let values = try args.object("values")?.values ?? [:]
            let ops = try skill.expanded(values)
            var out =
                try JSONSerialization.jsonObject(
                    with: try await edit(
                        project, ops: try JSONSerialization.data(withJSONObject: ops), dryRun: try args.bool("dry_run") ?? false,
                        check: check, progress: progress))
                as? [String: Any] ?? [:]
            out["skill"] = skill.name
            return try encode(out)
        default:
            throw args.fail("“action” is list, get, save, delete or run.")
        }
    }
}
