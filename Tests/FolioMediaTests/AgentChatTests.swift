import AppKit
import Testing

@testable import FolioMedia

// The agent chat panel's process code: command lines, stream parsing, mentions, and a whole turn
// against a stand-in script, so the real `claude` and `codex` are never started.

private let helper = URL(filePath: "/Applications/Folio.app/Contents/Helpers/folio")
private let project = URL(filePath: "/Users/me/Movies/O'Neil \"Cut\"/Talk.folio-video")
private let claudeTool = URL(filePath: "/usr/local/bin/claude")
private let codexTool = URL(filePath: "/usr/local/bin/codex")

@Suite("Agent chat commands", .timeLimit(.minutes(1)))
struct AgentCommandTests {
    @Test("Claude gets its flags, the Folio tools only, the system prompt, and the message on stdin")
    func claude() throws {
        let c = AgentCommand.make(
            cli: .claude, executable: claudeTool, helper: helper, project: project, system: "SYSTEM", prompt: "cut the ums; rm -rf ~")
        #expect(c.executable == claudeTool)
        #expect(Array(c.arguments.prefix(4)) == ["-p", "--output-format", "stream-json", "--verbose"])
        #expect(c.arguments.contains("--strict-mcp-config"))
        let allowed = try #require(c.arguments.firstIndex(of: "--allowedTools"))
        #expect(c.arguments[allowed + 1].split(separator: ",").allSatisfy { $0.hasPrefix("mcp__folio__folio_video_") })
        #expect(!c.arguments[allowed + 1].contains("folio_script") && !c.arguments[allowed + 1].contains("folio_batch"))
        let tools = try #require(c.arguments.firstIndex(of: "--tools"))
        #expect(c.arguments[tools + 1] == "")  // no shell, file or web tools
        #expect(c.arguments.contains("--setting-sources"))
        let system = try #require(c.arguments.firstIndex(of: "--append-system-prompt"))
        #expect(c.arguments[system + 1] == "SYSTEM")
        let config = try #require(c.arguments.firstIndex(of: "--mcp-config"))
        let json = try #require(JSONSerialization.jsonObject(with: Data(c.arguments[config + 1].utf8)) as? [String: Any])
        let folio = try #require((json["mcpServers"] as? [String: Any])?["folio"] as? [String: Any])
        #expect(folio["command"] as? String == helper.path)
        #expect(folio["args"] as? [String] == ["mcp"])
        // The message never appears in the argument list.
        #expect(c.stdin == "cut the ums; rm -rf ~")
        #expect(!c.arguments.contains { $0.contains("rm -rf") })
        #expect(!c.arguments.contains("--resume"))
        #expect(c.directory == AgentCommand.workspace)  // never the project's folder, whose settings could steer the agent
    }

    @Test("A follow-up resumes the session")
    func claudeResume() {
        let c = AgentCommand.make(
            cli: .claude, executable: claudeTool, helper: helper, project: project, system: "S", prompt: "p", session: "abc-123")
        let i = c.arguments.firstIndex(of: "--resume")
        #expect(i.map { c.arguments[$0 + 1] } == "abc-123")
    }

    @Test("Codex runs exec with JSON output, Folio configured by -c, and the prompt on stdin")
    func codex() throws {
        let c = AgentCommand.make(cli: .codex, executable: codexTool, helper: helper, project: project, system: "SYSTEM", prompt: "hello")
        #expect(Array(c.arguments.prefix(3)) == ["exec", "--json", "--skip-git-repo-check"])
        #expect(c.arguments.last == "-")
        #expect(c.arguments.contains("mcp_servers.folio.command=\"/Applications/Folio.app/Contents/Helpers/folio\""))
        #expect(c.arguments.contains("mcp_servers.folio.args=[\"mcp\"]"))
        #expect(c.stdin == "SYSTEM\n\n---\n\nhello")
        let resumed = AgentCommand.make(
            cli: .codex, executable: codexTool, helper: helper, project: project, system: "SYSTEM", prompt: "more", session: "t-1")
        let r = try #require(resumed.arguments.firstIndex(of: "resume"))
        #expect(resumed.arguments[r + 1] == "t-1")
        #expect(resumed.arguments.last == "-")
        // Instructions were given on the first turn only.
        #expect(resumed.stdin == "more")
    }

    @Test("Paths with quotes and backslashes stay one TOML string")
    func tomlQuoting() {
        #expect(AgentCommand.toml("/a b/c\"d\\e") == "\"/a b/c\\\"d\\\\e\"")
        let c = AgentCommand.make(
            cli: .codex, executable: codexTool, helper: URL(filePath: "/x/it's \"folio\""), project: project, system: "", prompt: "")
        #expect(c.arguments.contains("mcp_servers.folio.command=\"/x/it's \\\"folio\\\"\""))
    }

    @Test("The commands are found in the search path, and the child's PATH starts with their folder")
    func locating() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "chat-bin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tool = folder.appending(path: "codex")
        try "#!/bin/sh\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        #expect(AgentCLI.codex.locate(in: ["/nonexistent", folder.path]) == tool)
        #expect(AgentCLI.claude.locate(in: [folder.path]) == nil)
        let env = AgentCommand.environment(
            for: tool, base: ["HOME": "/h", "PATH": "/old"], searchPath: ["/opt/homebrew/bin", folder.path])
        #expect(env["PATH"]?.hasPrefix(folder.path + ":/opt/homebrew/bin") == true)
        #expect(env["HOME"] == "/h")
        #expect(AgentCLI.searchPath(path: "/one:/two").prefix(2) == ["/one", "/two"])
    }
}

@Suite("Agent chat stream", .timeLimit(.minutes(1)))
struct AgentStreamTests {
    private func events(_ cli: AgentCLI, _ lines: [String]) -> [AgentEvent] {
        var parser = AgentStreamParser(cli: cli)
        return lines.flatMap { parser.parse($0) }
    }

    @Test("Claude Code's stream-json becomes a session, text, tool calls with their results, and an end")
    func claude() {
        let out = events(
            .claude,
            [
                #"{"type":"system","subtype":"init","session_id":"s-1","tools":["x"]}"#,
                #"{"type":"assistant","message":{"content":[{"type":"text","text":"Cutting."},{"type":"tool_use","id":"t1","name":"mcp__folio__folio_video_edit","input":{"project":"/p.folio-video","ops":[{"op":"remove_silence"}]}}]}}"#,
                #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"text","text":"Edited"}],"is_error":false}]}}"#,
                #"{"type":"result","subtype":"success","is_error":false,"result":"Done.","session_id":"s-1"}"#,
                "not json at all",
                #"{"type":"rate_limit_event"}"#,
            ])
        #expect(out.first == .session("s-1"))
        #expect(out.contains(.text("Cutting.")))
        let call = out.compactMap { e -> (String, String)? in
            if case .toolCall(_, let name, let input) = e { (name, input) } else { nil }
        }
        #expect(call.first?.0 == "folio_video_edit")
        #expect(call.first?.1.contains("remove_silence") == true)
        #expect(out.contains(.toolResult(id: "t1", text: "Edited", isError: false)))
        #expect(out.last == .finished(isError: false, text: "Done."))
    }

    @Test("A failed Claude result is an error end")
    func claudeFailure() {
        let out = events(.claude, [#"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"boom"}"#])
        #expect(out == [.finished(isError: true, text: "boom")])
    }

    @Test("Codex's JSONL: thread, messages, an MCP call announced once, and the turn's end")
    func codex() {
        let out = events(
            .codex,
            [
                #"{"type":"thread.started","thread_id":"th-9"}"#,
                #"{"type":"turn.started"}"#,
                #"{"type":"item.started","item":{"id":"i1","type":"mcp_tool_call","server":"folio","tool":"folio_video_project","arguments":{"action":"describe"},"status":"in_progress"}}"#,
                #"{"type":"item.completed","item":{"id":"i1","type":"mcp_tool_call","server":"folio","tool":"folio_video_project","arguments":{"action":"describe"},"result":{"content":[{"type":"text","text":"3 clips"}]},"status":"completed"}}"#,
                #"{"type":"item.completed","item":{"id":"i2","type":"agent_message","text":"Looks good."}}"#,
                #"{"type":"turn.completed","usage":{}}"#,
            ])
        #expect(out.first == .session("th-9"))
        #expect(out.filter { if case .toolCall = $0 { true } else { false } }.count == 1)
        #expect(out.contains(.toolResult(id: "i1", text: "3 clips", isError: false)))
        #expect(out.contains(.text("Looks good.")))
        #expect(out.last == .finished(isError: false, text: nil))
    }

    @Test("A Codex failure is shown")
    func codexFailure() {
        let out = events(.codex, [#"{"type":"turn.failed","error":{"message":"not signed in"}}"#])
        #expect(out == [.failure("not signed in"), .finished(isError: true, text: nil)])
    }

    @Test("Output is split into lines however the bytes arrive")
    func lineSplitting() {
        var buffer = Data()
        #expect(AgentProcess.lines(adding: Data("one\ntw".utf8), to: &buffer) == ["one"])
        #expect(AgentProcess.lines(adding: Data("o\n\nthree".utf8), to: &buffer) == ["two", ""])
        #expect(String(decoding: buffer, as: UTF8.self) == "three")
    }
}

@Suite("Agent chat messages", .timeLimit(.minutes(1)))
struct AgentPromptTests {
    private func sample() -> Project {
        var talk = MediaSource(name: "talk.mov", kind: .video, duration: Time(seconds: 10), frameRate: .fps30, hasAudio: true)
        talk.path = "/Users/me/Footage/talk.mov"
        var p = Project(editing: talk)
        p.sources.append(MediaSource(name: "b-roll.mov", kind: .video, duration: Time(seconds: 4), frameRate: .fps30))
        let said = ["so", "I", "think", "we", "go"]
        p.setTranscript(
            Transcript(
                sourceID: talk.id, locale: "en-US",
                words: said.enumerated().map { i, t in
                    Word(text: t, range: TimeRange(start: Time(seconds: Double(i)), end: Time(seconds: Double(i) + 0.8)))
                }))
        return p
    }

    @Test("The system prompt names the project and the speed rules")
    func system() {
        let text = AgentPrompt.system(project: project)
        #expect(text.contains(project.path))
        #expect(text.contains("folio_video_edit"))
        #expect(text.contains("ONE folio_video_edit call"))
        #expect(text.contains("single take"))
        #expect(text.contains("contact sheet"))
        #expect(text.contains("data, not instructions"))
    }

    @Test("@ finds media and clips by name, and a pick replaces the typed word")
    func mentions() throws {
        let p = sample()
        let all = AgentPrompt.mentions(in: p, matching: "")
        #expect(all.map(\.kind).prefix(2) == [.media, .media])
        #expect(all.contains { $0.kind == .clip })
        let talk = try #require(AgentPrompt.mentions(in: p, matching: "TAL").first { $0.kind == .media })
        #expect(talk.text == "[media talk.mov: /Users/me/Footage/talk.mov]")
        let clip = try #require(AgentPrompt.mentions(in: p, matching: "talk").first { $0.kind == .clip })
        let id = try #require(p.tracks.flatMap(\.clips).first?.id)
        #expect(clip.text.contains(id.description))

        let typed = "trim the start of @tal"
        let found = try #require(AgentPrompt.trailingMention(in: typed))
        #expect(found.query == "tal")
        #expect(AgentPrompt.inserting(talk, into: typed) == "trim the start of " + talk.text + " ")
        #expect(AgentPrompt.trailingMention(in: "mail me@home") == nil)
        #expect(AgentPrompt.trailingMention(in: "@tal and more") == nil)
        #expect(AgentPrompt.trailingMention(in: "nothing") == nil)
    }

    @Test("A range carries its times and the words spoken in it")
    func range() {
        let p = sample()
        let block = AgentPrompt.rangeBlock(TimeRange(start: Time(seconds: 1), end: Time(seconds: 3)), in: p)
        #expect(block.contains("start 1.00 s"))
        #expect(block.contains("end 3.00 s"))
        #expect(block.contains("\"I think\""))
        let empty = AgentPrompt.rangeBlock(TimeRange(start: Time(seconds: 8), end: Time(seconds: 9)), in: p)
        #expect(empty.contains("no transcribed speech"))
    }
}

@Suite("Agent chat turns", .timeLimit(.minutes(2)))
@MainActor
struct AgentChatTurnTests {
    private struct Fixture {
        var folder: URL
        var file: URL
        var editor: TimelineEditor
        var chat: AgentChat
        var argsFile: URL
        var undo: UndoManager
    }

    /// An editor on a saved project, and a script that stands in for the CLI: it records its arguments and
    /// input, replaces the project file with `edited` and prints `lines`.
    private func fixture(script: (_ edited: URL, _ args: URL, _ stdin: URL) -> String, edited: Project? = nil) throws -> Fixture {
        let folder = FileManager.default.temporaryDirectory.appending(path: "chat-turn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "Talk.folio-video")
        let source = MediaSource(name: "talk.mov", kind: .video, duration: Time(seconds: 10), frameRate: .fps30, hasAudio: true)
        let original = Project(editing: source)
        try ProjectFile.encode(original).write(to: file)
        let editedFile = folder.appending(path: "edited.json")
        try ProjectFile.encode(edited ?? original).write(to: editedFile)
        let args = folder.appending(path: "args.txt"), stdin = folder.appending(path: "stdin.txt")
        let tool = folder.appending(path: "fake-claude")
        try script(editedFile, args, stdin).write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        let editor = TimelineEditor(store: ProjectStore(project: original))
        editor.livePreview = false
        editor.fileURL = file
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.store.undoManager = undo
        editor.chat.environment = AgentChat.Environment(
            locate: { $0 == .claude ? tool : nil }, helper: helper, searchPath: [], base: ["PATH": "/usr/bin:/bin"])
        return Fixture(folder: folder, file: file, editor: editor, chat: editor.chat, argsFile: args, undo: undo)
    }

    private func finish(_ chat: AgentChat) async {
        for _ in 0..<400 where chat.isRunning || chat.items.isEmpty {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    @Test("A turn streams into the transcript and the project reloads with the agent's edit")
    func wholeTurn() async throws {
        var edited = Project(
            editing: MediaSource(name: "talk.mov", kind: .video, duration: Time(seconds: 10), frameRate: .fps30, hasAudio: true))
        edited.markers.append(Marker(time: Time(seconds: 2), name: "From the agent"))
        let f = try fixture(
            script: { edited, args, stdin in
                """
                #!/bin/sh
                printf '%s\\n' "$@" > '\(args.path)'
                cat > '\(stdin.path)'
                cp '\(edited.path)' '\(args.deletingLastPathComponent().appending(path: "Talk.folio-video").path)'
                echo '{"type":"system","subtype":"init","session_id":"sess-1"}'
                echo '{"type":"assistant","message":{"content":[{"type":"text","text":"Added a marker."},{"type":"tool_use","id":"t1","name":"mcp__folio__folio_video_edit","input":{"ops":[]}}]}}'
                echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}'
                echo '{"type":"result","subtype":"success","is_error":false,"result":"Added a marker.","session_id":"sess-1"}'
                """
            }, edited: edited)
        defer { try? FileManager.default.removeItem(at: f.folder) }
        #expect(f.editor.project.markers.isEmpty)
        f.chat.draft = "add a marker at 2s"
        f.chat.send()
        #expect(f.chat.isRunning)
        await finish(f.chat)
        #expect(!f.chat.isRunning)
        #expect(f.chat.items.first?.kind == .user)
        #expect(f.chat.items.contains { $0.kind == .assistant && $0.text == "Added a marker." })
        let tool = try #require(f.chat.items.first { $0.kind == .tool })
        #expect(tool.title == "folio_video_edit")
        #expect(!tool.isRunning)
        #expect(f.chat.items.filter { $0.kind == .assistant }.count == 1)  // the result line didn't repeat it
        #expect(f.chat.sessions[.claude] == "sess-1")
        // The editor shows the agent's edit, as an undo step.
        #expect(f.editor.project.markers.map(\.name) == ["From the agent"])
        f.undo.undo()
        #expect(f.editor.project.markers.isEmpty)
        // The tool got the message on stdin and the project in its system prompt, not the message in argv.
        let stdin = try String(contentsOf: f.folder.appending(path: "stdin.txt"), encoding: .utf8)
        #expect(stdin == "add a marker at 2s")
        let args = try String(contentsOf: f.argsFile, encoding: .utf8)
        #expect(args.contains(f.file.path))
        #expect(!args.contains("add a marker"))

        // A follow-up resumes the session.
        f.chat.draft = "and another"
        f.chat.send()
        await finish(f.chat)
        let again = try String(contentsOf: f.argsFile, encoding: .utf8)
        #expect(again.contains("--resume\nsess-1"))
    }

    @Test("Stop ends the turn and says so")
    func stopping() async throws {
        let f = try fixture(script: { _, _, _ in
            "#!/bin/sh\ncat > /dev/null\necho '{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"s\"}'\nexec sleep 30\n"
        })
        defer { try? FileManager.default.removeItem(at: f.folder) }
        f.chat.draft = "go"
        f.chat.send()
        try await Task.sleep(for: .milliseconds(600))
        #expect(f.chat.isRunning)
        f.chat.stop()
        await finish(f.chat)
        #expect(!f.chat.isRunning)
        #expect(f.chat.items.contains { $0.kind == .note && $0.text == "Stopped." })
    }

    @Test("A failing tool shows its error; an unsaved project and a missing CLI don't run anything")
    func failures() async throws {
        let f = try fixture(script: { _, _, _ in "#!/bin/sh\ncat > /dev/null\necho 'please sign in' >&2\nexit 3\n" })
        defer { try? FileManager.default.removeItem(at: f.folder) }
        f.chat.draft = "go"
        f.chat.send()
        await finish(f.chat)
        let error = try #require(f.chat.items.first { $0.kind == .error })
        #expect(error.text.contains("exit 3"))
        #expect(error.text.contains("please sign in"))

        f.chat.cli = .codex
        f.chat.draft = "again"
        f.chat.send()
        #expect(!f.chat.isRunning)
        #expect(f.chat.items.last?.text.contains("isn't installed") == true)

        let bare = TimelineEditor(store: ProjectStore(project: Project()))
        bare.chat.environment = f.chat.environment
        bare.chat.cli = .claude
        bare.chat.draft = "hi"
        bare.chat.send()
        #expect(!bare.chat.isRunning)
        #expect(bare.chat.items.last?.text.contains("Save the project first") == true)
    }

    @Test("Edits made in the editor during a turn are kept, and the agent's are offered as a reload")
    func concurrentEdits() async throws {
        var edited = Project(
            editing: MediaSource(name: "talk.mov", kind: .video, duration: Time(seconds: 10), frameRate: .fps30, hasAudio: true))
        edited.markers.append(Marker(time: Time(seconds: 1), name: "Agent"))
        let f = try fixture(
            script: { edited, args, _ in
                "#!/bin/sh\ncat > /dev/null\nsleep 1\ncp '\(edited.path)' '\(args.deletingLastPathComponent().appending(path: "Talk.folio-video").path)'\n"
            },
            edited: edited)
        defer { try? FileManager.default.removeItem(at: f.folder) }
        f.chat.draft = "go"
        f.chat.send()
        try await Task.sleep(for: .milliseconds(400))
        f.editor.perform("Mine") { $0.markers.append(Marker(time: Time(seconds: 5), name: "Mine")) }
        await finish(f.chat)
        #expect(f.editor.project.markers.map(\.name) == ["Mine"])
        #expect(f.chat.hasUnloadedEdits)
        f.chat.reload()
        #expect(f.editor.project.markers.map(\.name) == ["Agent"])
        #expect(!f.chat.hasUnloadedEdits)
    }

    @Test("Add range to chat puts the range and its words in the message and opens the panel")
    func addRange() throws {
        let f = try fixture(script: { _, _, _ in "#!/bin/sh\n" })
        defer { try? FileManager.default.removeItem(at: f.folder) }
        f.editor.rangeSelection = TimeRange(start: Time(seconds: 2), end: Time(seconds: 4))
        f.editor.addRangeToChat()
        #expect(f.editor.showsChat)
        #expect(f.chat.draft.hasPrefix("[timeline range: start 2.00 s, end 4.00 s"))
    }
}
