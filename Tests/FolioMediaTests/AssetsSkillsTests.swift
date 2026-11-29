import AppKit
import Testing

@testable import FolioMedia

nonisolated private let allowAll: VideoAgent.PathCheck = { path, _ in URL(filePath: path) }

@Suite("Shared assets", .timeLimit(.minutes(1)))
struct AssetLibraryTests {
    private func library() throws -> (AssetLibrary, URL) {
        let folder = try TestMedia.folder()
        return (AssetLibrary(root: folder.appending(path: "Folio Assets")), folder)
    }

    @Test("Files are copied in by category and listed by name; nothing is replaced")
    func addAndList() throws {
        let (library, folder) = try library()
        let tone = try TestMedia.tone(in: folder)
        let a = try library.add(tone, as: "Bed", category: "Music/Calm")
        #expect(a.name == "Music/Calm/Bed.wav")
        #expect(a.kind == "audio")
        let b = try library.add(tone, as: "Bed.wav", category: "Music/Calm")
        #expect(b.name == "Music/Calm/Bed 2.wav")
        try "x".write(to: folder.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try library.add(folder.appending(path: "notes.txt")) }
        #expect(throws: (any Error).self) { try library.add(folder) }
        #expect(try library.list().map(\.name) == ["Music/Calm/Bed 2.wav", "Music/Calm/Bed.wav"])
        #expect(try library.list(query: "2").count == 1)
        #expect(try library.list(kind: "video").isEmpty)
        #expect(try library.resolve("Music/Calm/Bed.wav").lastPathComponent == "Bed.wav")
    }

    @Test("Names can't climb out, point at hidden files or follow links")
    func untrusted() throws {
        let (library, folder) = try library()
        let tone = try TestMedia.tone(in: folder)
        try library.add(tone, as: "ok")
        for bad in ["../tone.wav", "/etc/hosts", "a/../ok.wav", ".hidden.wav", "", "ok.wav/", "Music//x.wav", "ghost.wav"] {
            #expect(throws: (any Error).self) { try library.resolve(bad) }
        }
        // A link inside the library to a file outside it is neither listed nor resolved.
        try FileManager.default.createSymbolicLink(at: library.root.appending(path: "escape.wav"), withDestinationURL: tone)
        #expect(try library.list().map(\.name) == ["ok.wav"])
        #expect(throws: (any Error).self) { try library.resolve("escape.wav") }
        // A category link out of the library is refused when adding.
        try FileManager.default.createSymbolicLink(at: library.root.appending(path: "Out"), withDestinationURL: folder)
        #expect(throws: (any Error).self) { try library.add(tone, as: "x", category: "Out") }
    }

    @Test("import_asset puts the asset in the bin, in an Assets folder")
    func importing() async throws {
        let (library, folder) = try library()
        try library.add(try TestMedia.tone(in: folder), as: "Beep", category: "SFX")
        var p = Project()
        let r = try await VideoOps.$assetLibraryOverride.withValue(library) {
            try await VideoOps.apply(
                [["op": "import_asset", "asset": "SFX/Beep.wav", "tags": ["sfx"]]], to: &p,
                context: VideoOps.Context(check: allowAll, progress: nil))
        }
        #expect(r[0]["name"] as? String == "Beep.wav")
        #expect(p.sources.count == 1)
        #expect(p.sources[0].tags == ["sfx"])
        #expect(p.folderPath(p.sources[0].folder) == "Assets")
        await #expect(throws: (any Error).self) {
            _ = try await VideoOps.$assetLibraryOverride.withValue(library) {
                _ = try await VideoOps.apply(
                    [["op": "import_asset", "asset": "../x"]], to: &p, context: VideoOps.Context(check: allowAll, progress: nil))
            }
        }
    }
}

@Suite("Skills", .timeLimit(.minutes(1)))
struct SkillTests {
    private let sample: [String: Any] = [
        "name": "Podcast tighten", "description": "Cut dead air, then level the voice.",
        "parameters": ["target": ["description": "LUFS", "default": -16]],
        "ops": [
            ["op": "remove_silence", "min_s": 0.6],
            ["op": "normalize_loudness", "target_lufs": "${target}"],
            ["op": "marker", "at": 0, "name": "Tightened to ${target} LUFS"],
        ],
    ]

    @Test("A skill validates ops and keys, expands parameters by type, and rejects unknowns")
    func validation() throws {
        let skill = try Skill.parse(sample)
        let ops = try skill.expanded([:])
        #expect(ops[1]["target_lufs"] as? Int == -16)
        #expect(ops[2]["name"] as? String == "Tightened to -16 LUFS")
        #expect(try skill.expanded(["target": -14.5])[1]["target_lufs"] as? Double == -14.5)
        #expect(throws: (any Error).self) { try skill.expanded(["tempo": 1]) }

        func broken(_ change: (inout [String: Any]) -> Void) -> Bool {
            var s = sample
            change(&s)
            return (try? Skill.parse(s)) == nil
        }
        #expect(broken { $0["ops"] = [["op": "launch_missiles"]] })
        #expect(broken { $0["ops"] = [["op": "trim", "colour": 1]] })
        #expect(broken { $0["ops"] = [["op": "marker", "name": "${nope}", "at": 0]] })
        #expect(broken { $0["ops"] = [] })
        #expect(broken { $0["name"] = "../../evil" })
        #expect(broken { $0["name"] = String(repeating: "a", count: 61) })
        #expect(broken { $0["extra"] = 1 })
        #expect(broken { $0["parameters"] = ["bad name": ["default": 1]] })
        // Required parameters have no default.
        var needy = sample
        needy["parameters"] = ["target": ["description": "LUFS"]]
        #expect(throws: (any Error).self) { try Skill.parse(needy).expanded([:]) }
    }

    @Test("Saved skills list, replace only on request, and survive unreadable neighbours")
    func library() throws {
        let folder = try TestMedia.folder().appending(path: "Folio Skills")
        let library = SkillLibrary(root: folder)
        let skill = try Skill.parse(sample)
        let url = try library.save(skill)
        #expect(url.lastPathComponent == "podcast-tighten.json")
        #expect(throws: (any Error).self) { try library.save(skill) }
        try library.save(skill, replace: true)
        try "{ nope".write(to: folder.appending(path: "broken.json"), atomically: true, encoding: .utf8)
        try String(repeating: "x", count: 1_100_000).write(to: folder.appending(path: "huge.json"), atomically: true, encoding: .utf8)
        let outside = try TestMedia.folder().appending(path: "other.json")
        try JSONSerialization.data(withJSONObject: sample).write(to: outside)
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "linked.json"), withDestinationURL: outside)
        let listed = library.list()
        #expect(listed.skills.map(\.name) == ["Podcast tighten"])
        #expect(listed.broken.map(\.file) == ["broken.json"])
        #expect(try library.skill(named: "PODCAST TIGHTEN") == skill)
        #expect(throws: (any Error).self) { try library.skill(named: "linked") }
    }

    @Test("run applies the expanded ops to a project through the edit pipeline")
    func running() async throws {
        let folder = try TestMedia.folder()
        setenv("FOLIO_SKILLS_FOLDER", folder.appending(path: "skills").path, 1)
        defer { unsetenv("FOLIO_SKILLS_FOLDER") }
        var p = Project(editing: MediaSource(name: "a.mov", kind: .video, duration: Time(seconds: 10), frameRate: .fps30, hasAudio: true))
        let project = folder.appending(path: "p.folio-video")
        try VideoAgent.save(p, to: project)

        nonisolated func call(_ object: [String: Any], project: URL? = nil) async throws -> [String: Any] {
            let data = try await VideoAgent.skills(
                request: try JSONSerialization.data(withJSONObject: object), project: project, check: allowAll)
            return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        }
        let saved = try await call([
            "action": "save", "name": "Chapters", "description": "Two markers",
            "parameters": ["second": ["default": 5]],
            "ops": [["op": "marker", "at": 1, "name": "Start", "kind": "chapter"], ["op": "marker", "at": "${second}", "name": "Later"]],
        ])
        #expect(saved["saved"] as? String == "Chapters")
        #expect((try await call([:]))["skills"] as? [[String: Any]] != nil)
        #expect(try await call(["action": "get", "name": "chapters"])["name"] as? String == "Chapters")

        let dry = try await call(["action": "run", "name": "Chapters", "dry_run": true], project: project)
        #expect(dry["saved"] as? Bool == false)
        let ran = try await call(["action": "run", "name": "Chapters", "values": ["second": 7]], project: project)
        #expect(ran["skill"] as? String == "Chapters")
        p = try VideoAgent.load(project)
        #expect(p.markers.map(\.name) == ["Start", "Later"])
        #expect(p.markers[1].time == Time(seconds: 7))
        await #expect(throws: (any Error).self) {
            _ = try await call(["action": "run", "name": "Chapters", "values": ["x": 1]], project: project)
        }
        await #expect(throws: (any Error).self) { _ = try await call(["action": "run", "name": "Chapters"]) }
    }
}
