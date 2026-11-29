import AppKit
import Testing

@testable import FolioAgent

@Suite("Connect", .timeLimit(.minutes(1)))
struct ConnectTests {
    let binary = "/Applications/Folio.app/Contents/Helpers/folio"

    func object(_ text: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test("Merging JSON sets only mcpServers.folio and keeps everything else")
    func mergeKeepsOtherKeys() throws {
        let existing = #"{"theme":"dark","mcpServers":{"other":{"command":"x","args":["y"]},"folio":{"command":"/old","env":{"A":"1"}}}}"#
        let merged = try object(try #require(try Connect.merged(json: Data(existing.utf8), binary: binary)))
        #expect(merged["theme"] as? String == "dark")
        let servers = try #require(merged["mcpServers"] as? [String: Any])
        #expect((servers["other"] as? [String: Any])?["command"] as? String == "x")
        let folio = try #require(servers["folio"] as? [String: Any])
        #expect(folio["command"] as? String == binary)
        #expect(folio["args"] as? [String] == ["mcp"])
        #expect((folio["env"] as? [String: String]) == ["A": "1"])
    }

    @Test("Merging is a no-op when already set, and refuses broken files")
    func mergeEdges() throws {
        let done = try #require(try Connect.merged(json: nil, binary: binary))
        #expect(try Connect.merged(json: Data(done.utf8), binary: binary) == nil)
        #expect(throws: ConnectError.self) { try Connect.merged(json: Data("{nope".utf8), binary: binary) }
        #expect(throws: ConnectError.self) { try Connect.merged(json: Data(#"{"mcpServers":[]}"#.utf8), binary: binary) }
    }

    @Test("Appending the Codex TOML table is idempotent and keeps the file")
    func tomlAppend() throws {
        let existing = "model = \"o4\"\n\n[mcp_servers.other]\ncommand = \"x\""
        let once = try #require(Connect.appendedTOML(existing, binary: binary))
        #expect(once.hasPrefix(existing + "\n\n"))
        #expect(once.contains("[mcp_servers.folio]\ncommand = \"\(binary)\"\nargs = [\"mcp\"]\n"))
        #expect(Connect.appendedTOML(once, binary: binary) == nil)
        #expect(Connect.appendedTOML("[ mcp_servers.\"folio\" ]\ncommand = \"y\"\n", binary: binary) == nil)
        #expect(Connect.appendedTOML("", binary: "/a \"b\"")?.contains(#"command = "/a \"b\"""#) == true)
    }

    @Test("Cursor: plan, apply with a backup, then nothing left to do")
    func cursorRoundTrip() throws {
        let home = try makeTempFolder()
        let env = Connect.Environment(home: home, binary: URL(fileURLWithPath: binary), searchPath: [])
        let file = home.appending(path: ".cursor/mcp.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"mcpServers":{"other":{"command":"x"}}}"#.utf8).write(to: file)

        #expect(!Connect.isConnected(.cursor, in: env))
        let plan = try Connect.plan(for: .cursor, in: env)
        #expect(plan.changesSomething)
        #expect(plan.summary.contains("~/.cursor/mcp.json"))
        try Connect.apply(plan)
        #expect(Connect.isConnected(.cursor, in: env))
        #expect(FileManager.default.fileExists(atPath: file.path + ".folio-backup"))
        #expect(try Connect.plan(for: .cursor, in: env).action == .none)
    }

    @Test("VS Code, opencode, Windsurf and Gemini get their own key and entry shape")
    func otherJSONClients() throws {
        let home = try makeTempFolder()
        let env = Connect.Environment(home: home, binary: URL(fileURLWithPath: binary), searchPath: [])
        for client in [Connect.Client.vscode, .opencode, .windsurf, .gemini, .zed] {
            #expect(!Connect.isConnected(client, in: env))
            let plan = try Connect.plan(for: client, in: env)
            try Connect.apply(plan)
            #expect(Connect.isConnected(client, in: env), "\(client)")
            #expect(try Connect.plan(for: client, in: env).action == .none, "\(client)")
        }
        let vscode = try object(try String(contentsOf: Connect.configFile(.vscode, env), encoding: .utf8))
        let server = try #require((vscode["servers"] as? [String: Any])?["folio"] as? [String: Any])
        #expect(server["type"] as? String == "stdio")
        let opencode = try object(try String(contentsOf: Connect.configFile(.opencode, env), encoding: .utf8))
        let local = try #require((opencode["mcp"] as? [String: Any])?["folio"] as? [String: Any])
        #expect(local["command"] as? [String] == [binary, "mcp"])
    }

    @Test("Zed settings with comments are left alone and get a snippet instead")
    func zedComments() throws {
        let home = try makeTempFolder()
        let env = Connect.Environment(home: home, binary: URL(fileURLWithPath: binary), searchPath: [])
        let file = Connect.configFile(.zed, env)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = "// my settings\n{\n  \"theme\": \"One Dark\"\n}\n"
        try Data(text.utf8).write(to: file)
        guard case .manual(let snippet) = try Connect.plan(for: .zed, in: env).action else {
            Issue.record("expected a manual step")
            return
        }
        #expect(snippet.contains("\"context_servers\""))
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
    }

    @Test("Without the claude or codex commands, Folio prints or writes instead")
    func noCommands() throws {
        let home = try makeTempFolder()
        let env = Connect.Environment(home: home, binary: URL(fileURLWithPath: binary), searchPath: [])
        guard case .manual(let line) = try Connect.plan(for: .claude, in: env).action else {
            Issue.record("expected a manual step")
            return
        }
        #expect(line == "claude mcp add --scope user folio -- \(binary) mcp")
        guard case .write(let file, _) = try Connect.plan(for: .codex, in: env).action else {
            Issue.record("expected a file write")
            return
        }
        #expect(file.path.hasSuffix(".codex/config.toml"))
    }

    @Test("Install links ~/.local/bin/folio and is idempotent")
    func install() throws {
        let home = try makeTempFolder()
        let env = Connect.Environment(home: home, binary: URL(fileURLWithPath: binary), searchPath: [])
        try Connect.install(in: env)
        let link = home.appending(path: ".local/bin/folio").path
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == binary)
        #expect(try Connect.install(in: env).contains("already installed"))
    }

    @Test("Paths with spaces are quoted for the shell")
    func quoting() {
        #expect(Connect.shellLine(["claude", "/Volumes/My Disk/folio"]) == "claude '/Volumes/My Disk/folio'")
    }

    @Test("A client that floods stderr doesn't hang, and its error comes back")
    func floodedStderr() throws {
        // 200 KB on stderr, well past the 64 KB pipe buffer, then a failing exit.
        let script = "head -c 200000 /dev/zero | tr '\\0' x >&2; echo; echo boom >&2; exit 3"
        #expect {
            try Connect.run(["/bin/sh", "-c", script], timeout: 120)  // only proves it ends; a busy machine is slow
        } throws: { error in
            let message = (error as? ConnectError)?.message ?? ""
            return message.contains("failed") && message.contains("xxx")
        }
        try Connect.run(["/bin/sh", "-c", "head -c 200000 /dev/zero >&2; head -c 200000 /dev/zero"], timeout: 20)
    }

    @Test("A client that never exits is killed after the timeout")
    func timeout() {
        #expect {
            try Connect.run(["/bin/sleep", "30"], timeout: 0.5)
        } throws: { error in
            (error as? ConnectError)?.message.contains("didn't finish") == true
        }
    }
}
