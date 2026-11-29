import AppKit
import FolioConvert
import Testing

@testable import FolioAgent

/// Records every CLI call and answers from a table keyed by the first argument.
final class SpaceFake: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String]] = []
    var calls: [[String]] { lock.lock(); defer { lock.unlock() }; return recorded }
    private func record(_ args: [String]) {
        lock.lock()
        recorded.append(args)
        lock.unlock()
    }
    var replies: [String: SpaceCLI.RunResult] = [:]
    var showContent = Data()

    func env(installed: Bool = true, home: URL) -> SpaceCLI.Env {
        SpaceCLI.Env(executable: installed ? URL(fileURLWithPath: "/fake/space") : nil, home: home) { [self] _, args, _, out in
            record(args)
            if args.first == "show", let out { try? showContent.write(to: out) }
            return replies[args.first ?? ""] ?? SpaceCLI.RunResult(status: 0, stdout: "", stderr: "")
        }
    }
}

@Suite("Space tool", .timeLimit(.minutes(1)))
struct SpaceToolTests {
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "folio-space-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A fake Space with one drive "Work" mounted under `home/Space/Work`, holding Reports/q3.xlsx.
    func setup() throws -> (home: URL, file: URL, fake: SpaceFake, context: ToolContext) {
        let home = try folder()
        let dir = home.appending(path: "Space/Work/Reports")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "q3.xlsx")
        try Data("live".utf8).write(to: file)
        let fake = SpaceFake()
        fake.replies["drives"] = .init(status: 0, stdout: #"[{"id":"drv_1","name":"Work"}]"#, stderr: "")
        fake.replies["history"] = .init(status: 0, stdout: "2026-03-14T09:30:00Z  12 KB\n2026-03-10 08:00:00Z  11 KB\n", stderr: "")
        return (home, file, fake, ToolContext(policy: PathPolicy(roots: [home], home: home)))
    }

    func run(
        _ o: Agent.SpaceOptions, _ s: (home: URL, file: URL, fake: SpaceFake, context: ToolContext), installed: Bool = true
    ) async -> ToolOutput {
        await Agent.space(o, context: s.context, env: s.fake.env(installed: installed, home: s.home))
    }

    // MARK: Parsing

    @Test("drives --json parses arrays, wrapped lists and key spellings")
    func parseDrives() {
        let a = SpaceCLI.parseDrives(Data(#"[{"id":"d1","name":"Work","mountpoint":"/Users/me/Space/Work"},{"driveId":"d2"}]"#.utf8))
        #expect(a == [.init(id: "d1", name: "Work", mountPath: "/Users/me/Space/Work"), .init(id: "d2", name: "d2", mountPath: nil)])
        #expect(SpaceCLI.parseDrives(Data(#"{"drives":[{"id":"x","name":"X"}]}"#.utf8)).map(\.id) == ["x"])
        #expect(SpaceCLI.parseDrives(Data("not json".utf8)).isEmpty)
    }

    @Test("mounts lines give a name and a path")
    func parseMounts() {
        let m = SpaceCLI.parseMounts("NAME PATH\nPhotos -> /Users/me/Space/Photos (read-only)\n/Users/me/Space/My Drive\n")
        #expect(m.map(\.name) == ["Photos", "My Drive"])
        #expect(m.map(\.path) == ["/Users/me/Space/Photos", "/Users/me/Space/My Drive"])
    }

    @Test("whoami: signed in, out and empty")
    func whoami() {
        #expect(SpaceCLI.parseWhoami("Logged in as ann@example.com\n").user == "ann@example.com")
        #expect(SpaceCLI.parseWhoami("Not logged in. Run space login.").signedIn == false)
        #expect(SpaceCLI.parseWhoami("").signedIn == false)
    }

    @Test("history parses lines and JSON")
    func history() {
        let lines = SpaceCLI.parseHistory("v2  2026-03-14T09:30:00Z  12 KB\n2026-03-10 08:00:00Z 11 KB\nheader")
        #expect(lines.map(\.at) == ["2026-03-14T09:30:00Z", "2026-03-10T08:00:00Z"])
        #expect(lines[0].detail.contains("12 KB") && lines[1].detail == "11 KB")
        let json = SpaceCLI.parseHistory(#"[{"timestamp":"2026-01-01T00:00:00Z","size":5}]"#)
        #expect(json == [.init(at: "2026-01-01T00:00:00Z", detail: "size=5")])
    }

    @Test("a version time must be a full ISO 8601 time")
    func time() throws {
        #expect(try SpaceCLI.validateTime("2026-03-14T09:30:00Z") == "2026-03-14T09:30:00Z")
        #expect(try SpaceCLI.validateTime("2026-03-14T09:30:00.250Z") == "2026-03-14T09:30:00.250Z")
        #expect(throws: ConvertError.self) { try SpaceCLI.validateTime("--help") }
        #expect(throws: ConvertError.self) { try SpaceCLI.validateTime(nil) }
        #expect(try SpaceCLI.validateTime("2026-03-14 09:30:00") == "2026-03-14 09:30:00")
        #expect(throws: ConvertError.self) { try SpaceCLI.validateTime("-2026-03-14T09:30:00Z") }
        #expect(throws: ConvertError.self) { try SpaceCLI.validateTime("2026-03-14T09:30:00Z; rm") }
    }

    @Test("names, ids and drive paths that start with a dash are refused")
    func dashes() async throws {
        #expect(throws: ConvertError.self) { try SpaceCLI.noDash("-rf", "drive path") }
        #expect(try SpaceCLI.noDash("/-rf", "drive path") == "/-rf")
        let s = try setup()
        s.fake.replies["drives"] = .init(status: 0, stdout: #"[{"id":"--all","name":"Work"}]"#, stderr: "")
        var o = Agent.SpaceOptions()
        o.action = .history
        o.path = s.file.path
        let r = await run(o, s)
        #expect(r.isError && r.text.contains("can't start with"))
        #expect(!s.fake.calls.contains { $0.first == "history" })
        o.action = .mount
        o.drive = "-x"
        #expect(await run(o, s).isError)
        o.action = .upload
        o.paths = [s.file.path]
        o.drive = "Work"
        #expect(await run(o, s).text.contains("can't start with"))
    }

    // MARK: Mapping and arguments

    @Test("a local path maps to its drive and drive path; the longest mount wins")
    func mapping() throws {
        let home = try folder()
        let work = SpaceCLI.Drive(id: "d1", name: "Work", mountPath: nil)
        let nested = SpaceCLI.Drive(id: "d2", name: "Nested", mountPath: home.appending(path: "Space/Work/Nested").path)
        let file = home.appending(path: "Space/Work/Reports/Q3.xlsx").path
        let hit = SpaceCLI.driveLocation(of: file, drives: [work, nested], mounts: [], home: home)
        #expect(hit?.drive.id == "d1" && hit?.path == "/Reports/Q3.xlsx")
        let deeper = SpaceCLI.driveLocation(
            of: home.appending(path: "Space/Work/Nested/a.txt").path, drives: [work, nested], mounts: [], home: home)
        #expect(deeper?.drive.id == "d2" && deeper?.path == "/a.txt")
        #expect(SpaceCLI.driveLocation(of: home.appending(path: "Documents/a.txt").path, drives: [work], mounts: [], home: home) == nil)
        #expect(SpaceCLI.driveLocation(of: home.appending(path: "Space/Work").path, drives: [work], mounts: [], home: home) == nil)
    }

    @Test("argument arrays for each action")
    func arguments() throws {
        #expect(SpaceCLI.mountArgs(drive: "Work", mountpoint: nil, readOnly: false) == ["mount", "Work"])
        #expect(SpaceCLI.mountArgs(drive: "Work", mountpoint: "/m", readOnly: true) == ["mount", "Work", "/m", "--read-only"])
        #expect(SpaceCLI.unmountArgs("Work") == ["unmount", "Work"])
        #expect(SpaceCLI.historyArgs(driveID: "d", path: "/a b.txt") == ["history", "--bucket", "d", "/a b.txt"])
        #expect(SpaceCLI.showArgs(driveID: "d", path: "/a", at: "T") == ["show", "--bucket", "d", "/a", "--at", "T"])
        #expect(SpaceCLI.restoreArgs(driveID: "d", path: "/a", at: "T") == ["restore", "--bucket", "d", "/a", "--at", "T"])
        #expect(
            SpaceCLI.uploadArgs(sources: ["/x", "/y"], driveID: "d", folder: "/R", detach: true) == [
                "upload", "/x", "/y", "d:/R", "--detach",
            ])
        #expect(try SpaceCLI.normalizeFolder("Reports/./2026") == "/Reports/2026")
        #expect(try SpaceCLI.normalizeFolder(nil) == "/")
        #expect(throws: ConvertError.self) { try SpaceCLI.normalizeFolder("/a/../b") }
        #expect(throws: ConvertError.self) { try SpaceCLI.plainName("--all", "drive") }
    }

    @Test("the CLI is found on PATH and in the fixed folders")
    func locate() throws {
        let bin = try folder()
        let exe = bin.appending(path: "space")
        try Data("#!/bin/sh\n".utf8).write(to: exe)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        #expect(SpaceCLI.locate(environment: ["PATH": bin.path], fixed: [])?.lastPathComponent == "space")
        #expect(SpaceCLI.locate(environment: ["PATH": "/nonexistent"], fixed: [bin.path]) != nil)
        #expect(SpaceCLI.locate(environment: ["PATH": "/nonexistent"], fixed: ["/nonexistent2"]) == nil)
    }

    // MARK: The tool

    @Test("without Space, status says so and every other action errors clearly")
    func notInstalled() async throws {
        let s = try setup()
        var o = Agent.SpaceOptions()
        let status = await run(o, s, installed: false)
        #expect(!status.isError && status.structured["installed"] == false)
        for action in [Agent.SpaceOptions.Action.drives, .history, .restore] {
            o.action = action
            o.path = s.file.path
            o.at = "2026-03-14T09:30:00Z"
            let r = await run(o, s, installed: false)
            #expect(r.isError && r.text.contains("Space isn't installed"))
        }
        #expect(s.fake.calls.isEmpty)
    }

    @Test("a signed-out CLI maps to the sign-in message")
    func signedOut() async throws {
        let s = try setup()
        s.fake.replies["drives"] = .init(status: 1, stdout: "", stderr: "Error: not logged in")
        var o = Agent.SpaceOptions()
        o.action = .drives
        let r = await run(o, s)
        #expect(r.isError && r.text.contains("run space login in Terminal"))
    }

    @Test("history finds the drive and calls the CLI with its id and drive path")
    func historyAction() async throws {
        let s = try setup()
        var o = Agent.SpaceOptions()
        o.action = .history
        o.path = s.file.path
        let r = await run(o, s)
        #expect(!r.isError && r.structured["versions"]?.array?.count == 2)
        #expect(s.fake.calls.contains(["history", "--bucket", "drv_1", "/Reports/q3.xlsx"]))
    }

    @Test("a file off the drives is refused, and so is one outside the allowed folders")
    func notOnSpace() async throws {
        let s = try setup()
        let other = s.home.appending(path: "other.txt")
        try Data("x".utf8).write(to: other)
        var o = Agent.SpaceOptions()
        o.action = .history
        o.path = other.path
        #expect(await run(o, s).text.contains("isn't on a Space drive"))
        o.path = "/etc/hosts"
        #expect(await run(o, s).structured["error"]?["code"] == "PATH_NOT_ALLOWED")
    }

    @Test("restore is a dry run by default and only runs the CLI when dry_run is false")
    func restore() async throws {
        let s = try setup()
        var o = Agent.SpaceOptions()
        o.action = .restore
        o.path = s.file.path
        o.at = "2026-03-14T09:30:00Z"
        let dry = await run(o, s)
        #expect(dry.structured["dry_run"] == true)
        #expect(dry.structured["would_run"]?.array?.first == "space")
        #expect(!s.fake.calls.contains { $0.first == "restore" })
        o.dryRun = false
        let real = await run(o, s)
        #expect(!real.isError && real.structured["restored"] == true)
        #expect(s.fake.calls.contains(["restore", "--bucket", "drv_1", "/Reports/q3.xlsx", "--at", "2026-03-14T09:30:00Z"]))
        #expect(Agent.SpaceOptions().dryRun)
    }

    @Test("show writes a new file with a free name and never returns the content")
    func show() async throws {
        let s = try setup()
        s.fake.showContent = Data("old version".utf8)
        var o = Agent.SpaceOptions()
        o.action = .show
        o.path = s.file.path
        o.at = "2026-03-14T09:30:00Z"
        let first = await run(o, s)
        let second = await run(o, s)
        let a = try #require(first.structured["output"]?.string)
        let b = try #require(second.structured["output"]?.string)
        #expect(a != b && a.hasSuffix("q3 (version 2026-03-14T09-30-00Z).xlsx") && b.hasSuffix("2.xlsx"))
        #expect(try String(contentsOfFile: a, encoding: .utf8) == "old version")
        #expect(try String(contentsOf: s.file, encoding: .utf8) == "live")
        #expect(!first.text.contains("old version") && !first.structured.encoded.contains("old version"))
        s.fake.replies["show"] = .init(status: 1, stdout: "", stderr: "no such version")
        let failed = await run(o, s)
        #expect(failed.isError)
        #expect(try FileManager.default.contentsOfDirectory(atPath: s.file.deletingLastPathComponent().path).count == 3)
    }

    @Test("upload resolves the drive id, checks paths and builds the argument array")
    func upload() async throws {
        let s = try setup()
        var o = Agent.SpaceOptions()
        o.action = .upload
        o.drive = "work"
        o.paths = [s.file.path]
        o.folder = "Reports"
        o.detach = true
        let r = await run(o, s)
        #expect(!r.isError && r.structured["uploaded"] == 1)
        #expect(s.fake.calls.contains(["upload", PathPolicy.resolve(s.file.path), "drv_1:/Reports", "--detach"]))
        o.drive = "Nope"
        #expect(await run(o, s).isError)
        o.drive = "Work"
        o.paths = ["/etc/hosts"]
        #expect(await run(o, s).structured["error"]?["code"] == "PATH_NOT_ALLOWED")
        // A folder would upload its whole tree, denied files included.
        o.paths = [s.file.deletingLastPathComponent().path]
        let calls = s.fake.calls.count
        #expect(await run(o, s).isError)
        #expect(s.fake.calls.count == calls)
    }

    @Test("the MCP definition leads with the instead-of line and marks restore's risk")
    func definition() throws {
        let d = MCPTools.space.definition
        #expect(d["description"]?.string?.hasPrefix("Use instead of shelling out to the space CLI or guessing Space mount paths.") == true)
        #expect(d["description"]?.string?.contains("confirm with the user") == true)
        #expect(d["annotations"]?["idempotentHint"] == false)
        #expect(d["inputSchema"]?["properties"]?["dry_run"]?["default"] == true)
    }
}
