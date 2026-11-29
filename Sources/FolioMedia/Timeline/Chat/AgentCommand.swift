import Foundation

/// The agent command-line tools the chat panel can run: the person's own `claude` (Claude Code)
/// or `codex`. Folio never talks to a model itself; it starts one of these as a subprocess and
/// shows what it prints. The tool does its own networking, with the person's own account.
nonisolated enum AgentCLI: String, CaseIterable, Sendable, Identifiable {
    case claude, codex
    var id: String { rawValue }
    var title: String { self == .claude ? "Claude Code" : "Codex" }
    var installHint: String {
        switch self {
        case .claude: "npm install -g @anthropic-ai/claude-code, then run claude once in Terminal to sign in."
        case .codex: "npm install -g @openai/codex, then run codex once in Terminal to sign in."
        }
    }

    /// Folders searched for the commands. A GUI app doesn't inherit the shell's PATH, so this
    /// adds where installers put them (and every nvm Node version's bin folder).
    static func searchPath(home: URL = FileManager.default.homeDirectoryForCurrentUser, path: String? = nil) -> [String] {
        let fromEnvironment = (path ?? ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var extra = [
            home.path + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home.path + "/.claude/local", home.path + "/.npm-global/bin",
            home.path + "/.bun/bin", home.path + "/.volta/bin",
        ]
        let nvm = home.appending(path: ".nvm/versions/node")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: nvm.path)) ?? []
        extra += versions.sorted().reversed().map { nvm.path + "/" + $0 + "/bin" }
        return fromEnvironment + extra
    }

    /// The first executable called `rawValue` in `searchPath`.
    func locate(in searchPath: [String] = AgentCLI.searchPath()) -> URL? {
        searchPath.lazy.map { URL(fileURLWithPath: $0).appending(path: rawValue) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

/// A process to start: argument list (never a shell string), the text to write to its stdin,
/// and where to run it. Built by `AgentCommand.make`, which is pure so tests can check it.
nonisolated struct AgentCommand: Equatable, Sendable {
    var executable: URL
    var arguments: [String]
    var stdin: String
    var directory: URL

    /// The video tools the chat may use. Not `folio_script` or `folio_batch`, which reach every
    /// file tool, and not the file tools themselves: the chat edits the open project, nothing else.
    /// A FolioAgent test keeps this equal to `VideoTools.all`.
    static let videoTools = [
        "probe", "analyze", "project", "edit", "preview", "render", "history", "inspect_color", "export", "exports", "capture_frame",
        "inspect_media", "transcript", "voices", "media", "search", "assets", "manage_assets", "skills", "list_models",
        "generate_image", "generate_video", "generate_audio", "upscale_media", "interpolate_frames", "ai_transition", "ai_edit",
    ].map { "folio_video_" + $0 }

    /// The tools Claude Code may use, as it names them: the video tools, and none of its own.
    static let claudeAllowedTools = videoTools.map { "mcp__folio__" + $0 }.joined(separator: ",")

    /// An empty folder of Folio's own to run the command in, so settings, rules or MCP servers a
    /// project's folder might carry (`.claude/`, `AGENTS.md`, `.mcp.json`) never configure the agent.
    static let workspace = FileManager.default.temporaryDirectory.appending(path: "Folio Agent Chat")

    /// - Parameters:
    ///   - helper: the `folio` binary whose `mcp` command serves the tools.
    ///   - system: the instructions for the session. Claude gets them as an appended system prompt; Codex has
    ///     no such flag, so they open the first prompt of a session.
    ///   - session: the id of an earlier turn to continue.
    static func make(
        cli: AgentCLI, executable: URL, helper: URL, project: URL, system: String, prompt: String, session: String? = nil
    ) -> AgentCommand {
        let directory = workspace
        switch cli {
        case .claude:
            let config = Self.json(["mcpServers": ["folio": ["command": helper.path, "args": ["mcp"]]]])
            var args = [
                "-p", "--output-format", "stream-json", "--verbose",
                "--strict-mcp-config", "--mcp-config", config,
                "--allowedTools", claudeAllowedTools,
                // No built-in tools (shell, file edits, web), and only the person's own settings.
                "--tools", "", "--setting-sources", "user",
                "--append-system-prompt", system,
            ]
            if let session { args += ["--resume", session] }
            return AgentCommand(executable: executable, arguments: args, stdin: prompt, directory: directory)
        case .codex:
            var args = [
                "exec", "--json", "--skip-git-repo-check", "--sandbox", "read-only", "-C", directory.path,
                "-c", "mcp_servers.folio.command=" + toml(helper.path),
                "-c", "mcp_servers.folio.args=[" + toml("mcp") + "]",
            ]
            if let session { args += ["resume", session] }
            args.append("-")  // the prompt comes on stdin
            let text = session == nil ? system + "\n\n---\n\n" + prompt : prompt
            return AgentCommand(executable: executable, arguments: args, stdin: text, directory: directory)
        }
    }

    /// The environment for the child: the person's own, with the folders their command may need
    /// (`claude` and `codex` are Node scripts and look for `node`) first on PATH.
    static func environment(for executable: URL, base: [String: String], searchPath: [String]) -> [String: String] {
        var env = base
        let folders = [executable.deletingLastPathComponent().path] + searchPath + ["/usr/bin", "/bin"]
        var seen = Set<String>()
        env["PATH"] = folders.filter { seen.insert($0).inserted }.joined(separator: ":")
        return env
    }

    private static func json(_ object: [String: Any]) -> String {
        let data =
            (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// A TOML basic string.
    static func toml(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}
