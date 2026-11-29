import FolioKit
import Foundation

/// Saved, repeatable edits: a named list of `folio_video_edit` ops with a description and
/// optional parameters (`${music}` stands for a value given when the skill runs). One JSON
/// file per skill in `~/Movies/Folio Skills/` (or `FOLIO_SKILLS_FOLDER`), so people can read,
/// share and edit them; an agent or the editor's Skills menu runs them on any project.
///
/// Skill files are untrusted: size and shape are checked, links are never followed, every op
/// is validated against the op table, and running one goes through the same path rules as any
/// edit.
nonisolated struct Skill: Equatable, @unchecked Sendable {  // holds plain JSON, never mutated across threads
    struct Parameter: Equatable, @unchecked Sendable {
        var name: String
        var description: String
        /// `nil` when the caller has to give it.
        var defaultValue: Any?

        static func == (a: Parameter, b: Parameter) -> Bool {
            a.name == b.name && a.description == b.description && "\(a.defaultValue as Any)" == "\(b.defaultValue as Any)"
        }
    }

    var name: String
    var description: String
    var parameters: [Parameter]
    var ops: [[String: Any]]

    static func == (a: Skill, b: Skill) -> Bool {
        a.name == b.name && a.description == b.description && a.parameters == b.parameters
            && NSArray(array: a.ops).isEqual(to: b.ops)
    }

    static let maxOps = 200
    static let maxBytes = 1_000_000

    /// The JSON as stored.
    var json: [String: Any] {
        var out: [String: Any] = ["name": name, "description": description, "version": 1, "ops": ops]
        if !parameters.isEmpty {
            var p: [String: Any] = [:]
            for x in parameters {
                var o: [String: Any] = ["description": x.description]
                if let d = x.defaultValue { o["default"] = d }
                p[x.name] = o
            }
            out["parameters"] = p
        }
        return out
    }

    /// Reads and validates a skill from JSON (a file, or what an agent sent).
    static func parse(_ object: Any) throws -> Skill {
        guard let o = object as? [String: Any] else { throw FolioError("A skill is a JSON object with name, description and ops.") }
        let allowed: Set<String> = ["name", "description", "version", "ops", "parameters"]
        if let extra = Set(o.keys).subtracting(allowed).sorted().first {
            throw FolioError("A skill has no “\(extra)”. Keys: \(allowed.sorted().joined(separator: ", ")).")
        }
        guard let name = o["name"] as? String, Self.validName(name) else {
            throw FolioError("A skill needs a “name” of 1 to 60 letters, numbers, spaces, dots, dashes or underscores.")
        }
        let description = (o["description"] as? String) ?? ""
        guard description.count <= 500 else { throw FolioError("A description is at most 500 characters.") }
        guard let ops = o["ops"] as? [[String: Any]], !ops.isEmpty, ops.count <= maxOps else {
            throw FolioError("“ops” is a list of 1 to \(maxOps) edit ops.")
        }
        var parameters: [Parameter] = []
        if let raw = o["parameters"] {
            guard let table = raw as? [String: Any] else { throw FolioError("“parameters” is an object: {name: {description, default}}.") }
            for key in table.keys.sorted() {
                guard key.range(of: "^[A-Za-z][A-Za-z0-9_]{0,31}$", options: .regularExpression) != nil else {
                    throw FolioError("Parameter names are letters, numbers and underscores: “\(key)”.")
                }
                let spec = table[key] as? [String: Any] ?? [:]
                if let extra = Set(spec.keys).subtracting(["description", "default"]).sorted().first {
                    throw FolioError("Parameter “\(key)” has no “\(extra)”.")
                }
                parameters.append(Parameter(name: key, description: (spec["description"] as? String) ?? "", defaultValue: spec["default"]))
            }
        }
        let skill = Skill(name: name.trimmingCharacters(in: .whitespaces), description: description, parameters: parameters, ops: ops)
        try skill.validate()
        return skill
    }

    static func validName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed.count <= 60 && !trimmed.hasPrefix(".")
            && trimmed.range(of: "^[A-Za-z0-9 ._-]+$", options: .regularExpression) != nil
    }

    /// Every op is a known op with known keys, and every `${…}` names a parameter.
    func validate() throws {
        let known = Set(parameters.map(\.name))
        for (n, op) in ops.enumerated() {
            guard let name = op["op"] as? String, let keys = VideoOps.catalog[name] ?? VideoOps.extensions[name]?.keys else {
                throw FolioError("op \(n): “\((op["op"] as? String) ?? "?")” isn't an edit op.")
            }
            var rest = op
            rest["op"] = nil
            if let extra = Set(rest.keys).subtracting(keys).sorted().first {
                throw FolioError("op \(n) (\(name)): unknown key “\(extra)”. Known: \(keys.sorted().joined(separator: ", ")).")
            }
            for used in Self.placeholders(in: rest) where !known.contains(used) {
                throw FolioError("op \(n) (\(name)): ${\(used)} isn't a declared parameter.")
            }
        }
    }

    private static func placeholders(in value: Any) -> Set<String> {
        switch value {
        case let s as String:
            var found = Set<String>()
            var rest = Substring(s)
            while let start = rest.range(of: "${"), let end = rest[start.upperBound...].firstIndex(of: "}") {
                found.insert(String(rest[start.upperBound..<end]))
                rest = rest[rest.index(after: end)...]
            }
            return found
        case let a as [Any]: return a.reduce(into: Set<String>()) { $0.formUnion(placeholders(in: $1)) }
        case let d as [String: Any]: return d.values.reduce(into: Set<String>()) { $0.formUnion(placeholders(in: $1)) }
        default: return []
        }
    }

    /// The ops with `${name}` replaced: a string that is exactly one placeholder takes the
    /// value as given (any JSON type); inside longer text it's written as text.
    func expanded(_ given: [String: Any]) throws -> [[String: Any]] {
        let known = Set(parameters.map(\.name))
        if let extra = Set(given.keys).subtracting(known).sorted().first {
            throw FolioError("“\(extra)” isn't a parameter of “\(name)”. Parameters: \(known.sorted().joined(separator: ", ")).")
        }
        var values: [String: Any] = [:]
        for p in parameters {
            guard let v = given[p.name] ?? p.defaultValue else {
                throw FolioError("“\(name)” needs a value for “\(p.name)”\(p.description.isEmpty ? "" : " (\(p.description))").")
            }
            values[p.name] = v
        }
        func fill(_ value: Any) -> Any {
            switch value {
            case let s as String:
                if s.hasPrefix("${"), s.hasSuffix("}"), s.dropFirst(2).dropLast().allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }),
                    let v = values[String(s.dropFirst(2).dropLast())]
                {
                    return v
                }
                var out = s
                for (k, v) in values { out = out.replacingOccurrences(of: "${\(k)}", with: "\(v)") }
                return out
            case let a as [Any]: return a.map(fill)
            case let d as [String: Any]: return d.mapValues(fill)
            default: return value
            }
        }
        return ops.map { fill($0) as? [String: Any] ?? $0 }
    }
}

/// The folder of skill files.
nonisolated struct SkillLibrary: Sendable {
    let root: URL

    static var shared: SkillLibrary {
        if let custom = ProcessInfo.processInfo.environment["FOLIO_SKILLS_FOLDER"], !custom.isEmpty {
            return SkillLibrary(root: URL(filePath: (custom as NSString).expandingTildeInPath))
        }
        let movies =
            FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Movies")
        return SkillLibrary(root: movies.appending(path: "Folio Skills"))
    }

    private var base: URL { root.resolvingSymlinksInPath() }

    private func file(for name: String) -> URL {
        let slug = name.lowercased().map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" ? $0 : "-" }
        return base.appending(path: String(slug).trimmingCharacters(in: CharacterSet(charactersIn: "-.")) + ".json")
    }

    /// A regular file directly in the folder: never a link, never a folder, not huge.
    private func readable(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { return false }
        return v.isRegularFile == true && v.isSymbolicLink != true && (v.fileSize ?? 0) <= Skill.maxBytes
            && AssetLibrary.plain(url.resolvingSymlinksInPath().deletingLastPathComponent()) == AssetLibrary.plain(base)
    }

    /// Every valid skill, by name; files that don't parse are listed in `broken` with the reason.
    func list() -> (skills: [Skill], broken: [(file: String, error: String)]) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path(percentEncoded: false)) else { return ([], []) }
        var skills: [Skill] = []
        var broken: [(String, String)] = []
        for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let url = base.appending(path: name)
            guard readable(url) else { continue }
            do {
                guard let data = FileManager.default.contents(atPath: url.path(percentEncoded: false)) else { continue }
                skills.append(try Skill.parse(try JSONSerialization.jsonObject(with: data)))
            } catch {
                broken.append((name, error.localizedDescription))
            }
        }
        return (skills.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, broken)
    }

    func skill(named name: String) throws -> Skill {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        guard let hit = list().skills.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) else {
            let names = list().skills.map(\.name)
            throw FolioError("No skill “\(name)”.\(names.isEmpty ? " There are none yet." : " Skills: \(names.joined(separator: ", ")).")")
        }
        return hit
    }

    /// Writes the skill; an existing one is only replaced when `replace` is set.
    @discardableResult
    func save(_ skill: Skill, replace: Bool = false) throws -> URL {
        try skill.validate()
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let existing = list().skills.first { $0.name.caseInsensitiveCompare(skill.name) == .orderedSame }
        if existing != nil, !replace {
            throw FolioError("There's already a skill called “\(skill.name)”. Pass replace: true to overwrite it.")
        }
        let url = file(for: existing?.name ?? skill.name)
        let data = try JSONSerialization.data(withJSONObject: skill.json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        guard data.count <= Skill.maxBytes else { throw FolioError("That skill is too big.") }
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)), !readable(url) {
            throw FolioError("\(url.lastPathComponent) in the skills folder isn't a plain file.")
        }
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Moves the skill's file to the Trash.
    func delete(_ name: String) throws {
        let skill = try skill(named: name)
        let url = file(for: skill.name)
        guard readable(url) else { throw FolioError("Couldn't find the file for “\(skill.name)”.") }
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}
