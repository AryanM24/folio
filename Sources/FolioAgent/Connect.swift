public import Foundation
import Synchronization

/// Registers Folio's MCP server with agent clients. Used by `folio connect` and the app's
/// Settings > Agents pane.
///
/// This edits another app's configuration, so it always works in two steps: ``plan(for:in:)``
/// says exactly what would change, and only ``apply(_:)`` changes anything. File edits touch
/// only the `folio` entry, keep a backup and are written atomically.
public nonisolated enum Connect {
    public enum Client: String, CaseIterable, Sendable, Identifiable {
        case claude, claudeDesktop = "claude-desktop", cursor, codex, vscode, windsurf, zed, gemini, opencode
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .claude: "Claude Code"
            case .claudeDesktop: "Claude Desktop"
            case .cursor: "Cursor"
            case .codex: "Codex"
            case .vscode: "VS Code"
            case .windsurf: "Windsurf"
            case .zed: "Zed"
            case .gemini: "Gemini CLI"
            case .opencode: "opencode"
            }
        }

        /// The key that holds servers in a JSON config, for clients that use one.
        var serversKey: String? {
            switch self {
            case .claude, .codex: nil
            case .claudeDesktop, .cursor, .windsurf, .gemini: "mcpServers"
            case .vscode: "servers"
            case .zed: "context_servers"
            case .opencode: "mcp"
            }
        }

        /// What `serversKey.folio` should hold.
        func entry(binary: String) -> [String: Any] {
            switch self {
            case .vscode: ["type": "stdio", "command": binary, "args": ["mcp"]]
            case .opencode: ["type": "local", "command": [binary, "mcp"], "enabled": true]
            default: ["command": binary, "args": ["mcp"]]
            }
        }
    }

    public static let targets = Client.allCases

    public struct Plan: Sendable {
        public enum Action: Sendable, Equatable {
            /// Already set up; nothing to do.
            case none
            /// Run these commands in order (`claude mcp add …`).
            case run([[String]])
            /// Replace this file with new contents (after a backup).
            case write(URL, String)
            /// Folio can't do it itself; show this to the person.
            case manual(String)
        }
        public let client: Client
        public let action: Action
        /// What will change, in plain words, shown before anything happens.
        public let summary: String
        public let warnings: [String]
        public var changesSomething: Bool {
            switch action {
            case .run, .write: true
            case .none, .manual: false
            }
        }
    }

    /// Where to look and what to register. Tests pass their own.
    public struct Environment: Sendable {
        public var home: URL
        public var binary: URL
        /// Folders searched for the `claude` and `codex` commands.
        public var searchPath: [String]

        public init(home: URL, binary: URL, searchPath: [String]) {
            self.home = home
            self.binary = binary
            self.searchPath = searchPath
        }

        public static var current: Environment {
            let home = FileManager.default.homeDirectoryForCurrentUser
            // GUI apps don't inherit the shell PATH, so also look where installers put these.
            let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            let extra = [home.path + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home.path + "/.claude/local"]
            return Environment(home: home, binary: binaryURL, searchPath: path + extra)
        }
    }

    /// The `folio` binary to register: this executable when it's the CLI, else the helper
    /// inside the running app, else (a SwiftPM build of the app) the sibling `folio-cli`.
    public static var binaryURL: URL {
        let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
        if exe.lastPathComponent == "folio" || exe.lastPathComponent == "folio-cli" { return exe }
        if Bundle.main.bundleURL.pathExtension == "app" { return Bundle.main.bundleURL.appending(path: "Contents/Helpers/folio") }
        return exe.deletingLastPathComponent().appending(path: "folio-cli")
    }

    /// The one-liner people can paste into Terminal.
    public static func claudeCommand(binary: URL = binaryURL) -> String {
        shellLine(["claude", "mcp", "add", "--scope", "user", "folio", "--", binary.path, "mcp"])
    }

    // MARK: Plan

    public static func plan(for client: Client, in env: Environment = .current) throws -> Plan {
        let binary = env.binary.path
        let warnings = self.warnings(for: env.binary)
        switch client {
        case .claude:
            let configured = claudeEntry(env)
            if configured?["command"] as? String == binary {
                return Plan(client: client, action: .none, summary: "Claude Code already uses Folio.", warnings: warnings)
            }
            let add = ["mcp", "add", "--scope", "user", "folio", "--", binary, "mcp"]
            guard let claude = find("claude", in: env) else {
                return Plan(
                    client: client, action: .manual(claudeCommand(binary: env.binary)),
                    summary: "Folio couldn't find the claude command. Run this in Terminal:\n\(claudeCommand(binary: env.binary))",
                    warnings: warnings)
            }
            var commands = [[claude] + add]
            if configured != nil { commands.insert([claude, "mcp", "remove", "--scope", "user", "folio"], at: 0) }
            return Plan(
                client: client, action: .run(commands), summary: "Runs:\n" + commands.map(shellLine).joined(separator: "\n"),
                warnings: warnings)

        case .claudeDesktop, .cursor, .vscode, .windsurf, .zed, .gemini, .opencode:
            let file = configFile(client, env)
            let existing = try? Data(contentsOf: file)
            let key = client.serversKey ?? "mcpServers"
            let entry = shellJSON(client.entry(binary: binary))
            let result: String?
            do {
                result = try merged(json: existing, binary: binary, client: client)
            } catch  where client == .zed {
                // Zed's settings usually have comments; rewriting would drop them, so hand it over.
                if isConnected(.zed, in: env) {
                    return Plan(client: client, action: .none, summary: "Zed already has a folio server.", warnings: warnings)
                }
                let snippet = "\"\(key)\": {\n  \"folio\": \(entry.replacing("\n", with: "\n  "))\n}"
                return Plan(
                    client: client, action: .manual(snippet),
                    summary:
                        "\(tilde(file, env)) has comments, so Folio left it alone. Add this to it in Zed (zed: open settings):\n\(snippet)",
                    warnings: warnings)
            }
            guard let merged = result else {
                return Plan(client: client, action: .none, summary: "\(client.title) already uses Folio.", warnings: warnings)
            }
            let backup = existing == nil ? "" : " A backup goes to \(file.lastPathComponent).folio-backup."
            return Plan(
                client: client, action: .write(file, merged),
                summary: "Sets \(key).folio in \(tilde(file, env)) to:\n\(entry)\nOther settings stay as they are.\(backup)",
                warnings: warnings)

        case .codex:
            let file = configFile(client, env)
            let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            guard let appended = appendedTOML(existing, binary: binary) else {
                return Plan(client: client, action: .none, summary: "Codex already has a folio server.", warnings: warnings)
            }
            if let codex = find("codex", in: env) {
                let command = [codex, "mcp", "add", "folio", "--", binary, "mcp"]
                return Plan(client: client, action: .run([command]), summary: "Runs:\n" + shellLine(command), warnings: warnings)
            }
            let added = String(appended.dropFirst(existing.count)).trimmingCharacters(in: .newlines)
            return Plan(
                client: client, action: .write(file, appended), summary: "Appends to \(tilde(file, env)):\n\(added)", warnings: warnings)
        }
    }

    /// Carries out a plan. Returns a one-line confirmation.
    @discardableResult
    public static func apply(_ plan: Plan) throws -> String {
        switch plan.action {
        case .none:
            return plan.summary
        case .manual(let text):
            return text
        case .run(let commands):
            for command in commands { try run(command) }
            return "Connected \(plan.client.title). Restart it, or start a new session, to load Folio."
        case .write(let file, let contents):
            let fm = FileManager.default
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: file.path) {
                let backup = file.appendingPathExtension("folio-backup")
                try? fm.removeItem(at: backup)
                try fm.copyItem(at: file, to: backup)
            }
            try Data(contents.utf8).write(to: file, options: .atomic)
            return "Connected \(plan.client.title). Restart it to load Folio."
        }
    }

    /// Whether the client's configuration has a `folio` server.
    public static func isConnected(_ client: Client, in env: Environment = .current) -> Bool {
        switch client {
        case .claude:
            return claudeEntry(env) != nil
        case .claudeDesktop, .cursor, .vscode, .windsurf, .zed, .gemini, .opencode:
            guard let data = try? Data(contentsOf: configFile(client, env)),
                let root = try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any]
            else { return false }
            return (root[client.serversKey ?? "mcpServers"] as? [String: Any])?["folio"] != nil
        case .codex:
            return appendedTOML((try? String(contentsOf: configFile(client, env), encoding: .utf8)) ?? "", binary: "") == nil
        }
    }

    // MARK: Install the command

    /// Symlinks `~/.local/bin/folio` to the binary. No admin rights needed.
    @discardableResult
    public static func install(in env: Environment = .current) throws -> String {
        let fm = FileManager.default
        let bin = env.home.appending(path: ".local/bin")
        let link = bin.appending(path: "folio")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        if let target = try? fm.destinationOfSymbolicLink(atPath: link.path) {
            if target == env.binary.path { return "folio is already installed at \(tilde(link, env))." }
            try fm.removeItem(at: link)  // removes the link only, never what it points at
        } else if fm.fileExists(atPath: link.path) {
            throw ConnectError("\(tilde(link, env)) already exists and isn't a link to Folio. Move it away and try again.")
        }
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: env.binary.path)
        var message = "Installed \(tilde(link, env)) → \(env.binary.path)."
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        if !path.contains(bin.path) {
            message += "\n~/.local/bin isn't on your PATH. Add it with:\n  echo 'export PATH=\"$HOME/.local/bin:$PATH\"' >> ~/.zshrc"
        }
        return message
    }

    // MARK: Pieces (internal for tests)

    static func configFile(_ client: Client, _ env: Environment) -> URL {
        switch client {
        case .claude: env.home.appending(path: ".claude.json")
        case .claudeDesktop: env.home.appending(path: "Library/Application Support/Claude/claude_desktop_config.json")
        case .cursor: env.home.appending(path: ".cursor/mcp.json")
        case .codex: env.home.appending(path: ".codex/config.toml")
        case .vscode: env.home.appending(path: "Library/Application Support/Code/User/mcp.json")
        case .windsurf: env.home.appending(path: ".codeium/windsurf/mcp_config.json")
        case .zed: env.home.appending(path: ".config/zed/settings.json")
        case .gemini: env.home.appending(path: ".gemini/settings.json")
        case .opencode: env.home.appending(path: ".config/opencode/opencode.json")
        }
    }

    /// Claude Code keeps user-scope servers in `~/.claude.json` under `mcpServers`.
    static func claudeEntry(_ env: Environment) -> [String: Any]? {
        guard let data = try? Data(contentsOf: configFile(.claude, env)),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return (root["mcpServers"] as? [String: Any])?["folio"] as? [String: Any]
    }

    /// The config with `<servers key>.folio` set, or `nil` when it's already right.
    /// Other keys, including other keys of an existing folio entry (like `env`), are kept.
    static func merged(json existing: Data?, binary: String, client: Client = .cursor) throws -> String? {
        let key = client.serversKey ?? "mcpServers"
        var root: [String: Any] = [:]
        if let existing, !String(decoding: existing, as: UTF8.self).allSatisfy(\.isWhitespace) {
            guard let object = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw ConnectError("The config file isn't valid JSON, so Folio left it alone. Fix it, or add the entry by hand.")
            }
            root = object
        }
        var servers: [String: Any] = [:]
        if let value = root[key] {
            guard let dict = value as? [String: Any] else {
                throw ConnectError("\(key) in the config file isn't an object, so Folio left it alone.")
            }
            servers = dict
        }
        var entry = servers["folio"] as? [String: Any] ?? [:]
        let wanted = client.entry(binary: binary)
        if wanted.allSatisfy({ (entry[$0.key] as? NSObject)?.isEqual($0.value) == true }) { return nil }
        entry.merge(wanted) { $1 }
        servers["folio"] = entry
        root[key] = servers
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    /// `existing` plus a `[mcp_servers.folio]` table, or `nil` if one is already there.
    /// Appending (never rewriting) keeps a hand-edited file intact.
    static func appendedTOML(_ existing: String, binary: String) -> String? {
        let headers: Set<String> = ["[mcp_servers.folio]", "[mcp_servers.\"folio\"]", "[mcp_servers.'folio']"]
        let present = existing.split(whereSeparator: \.isNewline).contains { line in
            headers.contains(line.filter { !$0.isWhitespace })
        }
        if present { return nil }
        let escaped = binary.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"")
        let separator = existing.isEmpty ? "" : existing.hasSuffix("\n") ? "\n" : "\n\n"
        return existing + separator + "[mcp_servers.folio]\ncommand = \"\(escaped)\"\nargs = [\"mcp\"]\n"
    }

    static func warnings(for binary: URL) -> [String] {
        let path = binary.path
        var warnings: [String] = []
        if path.contains("/AppTranslocation/") {
            warnings.append(
                "Folio is running from a temporary location. Move it to Applications and open it again, or this path will stop working.")
        } else if path.contains("/Downloads/") {
            warnings.append("Folio is in Downloads. Move it to Applications first so the path keeps working.")
        } else if path.contains("/.build/") {
            warnings.append("This is a development build; the path changes when you rebuild.")
        }
        if !FileManager.default.isExecutableFile(atPath: path) { warnings.append("There's no folio binary at \(path).") }
        return warnings
    }

    static func find(_ command: String, in env: Environment) -> String? {
        env.searchPath.lazy.map { ($0 as NSString).appendingPathComponent(command) }.first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    /// Runs `command`, reading its stdout and stderr while it runs (a client that fills a
    /// 64 KB pipe would otherwise block forever) and killing it after `timeout` seconds.
    static func run(_ command: [String], timeout: TimeInterval = 120) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        // `claude` is a Node script; from a GUI app, `env node` needs the usual folders on PATH.
        var environment = ProcessInfo.processInfo.environment
        let folder = URL(fileURLWithPath: command[0]).deletingLastPathComponent().path
        environment["PATH"] = [folder, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", environment["PATH"] ?? ""].joined(
            separator: ":")
        process.environment = environment
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let drained = DispatchGroup()
        let collected = Mutex<[Int: Data]>([:])
        for (key, pipe) in [1: output, 2: errors] {
            DispatchQueue.global().async(group: drained) {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                collected.withLock { $0[key] = data }
            }
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            throw ConnectError("\(shellLine(command)) didn't finish within \(Int(timeout)) seconds.")
        }
        // A grandchild could keep the pipes open; don't wait on it for long.
        _ = drained.wait(timeout: .now() + 2)
        guard process.terminationStatus == 0 else {
            let text = collected.withLock { $0[2]?.isEmpty == false ? $0[2] : $0[1] } ?? Data()
            let message = String(decoding: text.prefix(4096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw ConnectError("\(shellLine(command)) failed: \(message.isEmpty ? "exit \(process.terminationStatus)" : message)")
        }
    }

    static func shellLine(_ words: [String]) -> String {
        words.map { word in
            word.allSatisfy({ $0.isLetter || $0.isNumber || "-_./=:@".contains($0) })
                ? word : "'" + word.replacing("'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    private static func shellJSON(_ object: [String: Any]) -> String {
        let data =
            (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func tilde(_ url: URL, _ env: Environment) -> String {
        let home = env.home.path
        return url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
    }
}

public nonisolated struct ConnectError: Error, LocalizedError, Sendable {
    public let message: String
    init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
