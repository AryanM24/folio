import FolioMedia
import Foundation

/// Who does the thinking for the agent panel: a model reached with the person's own API key, a
/// model running on this Mac, or a coding CLI they already have installed.
enum AgentProvider: String, CaseIterable, Identifiable {
    case anthropic, openai, google, openrouter, ollama, lmstudio, claude, codex, gemini

    var id: String { rawValue }

    var title: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openai: "OpenAI"
        case .google: "Google"
        case .openrouter: "OpenRouter"
        case .ollama: "Ollama"
        case .lmstudio: "LM Studio"
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        }
    }

    enum Kind { case key, local, cli }

    var kind: Kind {
        switch self {
        case .anthropic, .openai, .google, .openrouter: .key
        case .ollama, .lmstudio: .local
        case .claude, .codex, .gemini: .cli
        }
    }

    /// The environment variable Mastra's model router reads the key from.
    var keyVariable: String? {
        switch self {
        case .anthropic: "ANTHROPIC_API_KEY"
        case .openai: "OPENAI_API_KEY"
        case .google: "GOOGLE_GENERATIVE_AI_API_KEY"
        case .openrouter: "OPENROUTER_API_KEY"
        default: nil
        }
    }

    /// The command for a CLI provider.
    var command: String? {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .gemini: "gemini"
        default: nil
        }
    }

    var defaultModel: String {
        switch self {
        case .anthropic: "claude-sonnet-5-5"
        case .openai: "gpt-6.2-sol"
        case .google: "gemini-3.8-flash"
        case .openrouter: "anthropic/claude-sonnet-5-5"
        case .ollama: "llama3.2"
        case .lmstudio: "local-model"
        case .claude, .codex, .gemini: ""
        }
    }

    // MARK: Saved choices

    private static let providerKey = "agent.provider"
    static let keys = APIKeyStore(service: "app.folio.agent")

    static var current: AgentProvider {
        get { UserDefaults.standard.string(forKey: providerKey).flatMap(AgentProvider.init) ?? .anthropic }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: providerKey) }
    }

    var model: String {
        get { UserDefaults.standard.string(forKey: "agent.model.\(rawValue)").flatMap { $0.isEmpty ? nil : $0 } ?? defaultModel }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "agent.model.\(rawValue)") }
    }

    var apiKey: String? { kind == .key ? Self.keys.key(account: rawValue) : nil }
}

/// Where Node and the coding CLIs are. Apps don't inherit the Terminal's PATH, so this asks the
/// person's login shell once, then looks in each folder on it.
enum AgentEnvironment {
    struct Found: Sendable {
        var path: String
        var node: String?
        var tools: [String: String]
    }

    private static var cached: Task<Found, Never>?

    static func find() async -> Found {
        if let cached { return await cached.value }
        let task = Task.detached(priority: .userInitiated) { scan() }
        cached = task
        return await task.value
    }

    /// Looks again, after the person installs something.
    static func refresh() { cached = nil }

    nonisolated private static func scan() -> Found {
        let fallback = ["/opt/homebrew/bin", "/usr/local/bin", "\(NSHomeDirectory())/.local/bin", "/usr/bin", "/bin"]
        let shellPath = loginShellPath() ?? ""
        var folders: [String] = []
        for folder in shellPath.split(separator: ":").map(String.init) + fallback where !folders.contains(folder) {
            folders.append(folder)
        }
        func locate(_ name: String) -> String? {
            folders.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
        }
        var tools: [String: String] = [:]
        for name in ["claude", "codex", "gemini"] { tools[name] = locate(name) }
        return Found(path: folders.joined(separator: ":"), node: locate("node"), tools: tools)
    }

    /// `$PATH` as an interactive login shell sets it. Anything the shell prints first is skipped.
    nonisolated private static func loginShellPath() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        process.arguments = ["-ilc", "echo __FOLIO_PATH__$PATH"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate() }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return output.components(separatedBy: "__FOLIO_PATH__").last?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
