import AppKit
import FolioKit
import Observation

/// The chat panel's state: a transcript, a draft, and the turn that is running. A turn starts the
/// person's own `claude` or `codex` as a subprocess (see `AgentCommand`), streams what it prints
/// into `items`, and on the way out reloads the project from disk so the editor shows the agent's edits.
///
/// Editing is kept safe in three ways: the project is saved before the agent starts (and a failed
/// save stops the turn), an unsaved project can't run at all, and if the person edited while the
/// agent worked, their version is kept and the agent's is offered as a reload instead of replacing it.
@Observable
final class AgentChat {
    struct Item: Identifiable, Equatable {
        enum Kind { case user, assistant, thinking, tool, note, error }
        let id = UUID()
        var kind: Kind
        var text: String
        /// Tools: the tool's name, and its id to pair the result with.
        var title = ""
        var toolID = ""
        var isError = false
        var isRunning = false
    }

    /// Where the commands are and which `folio` serves the tools. Tests replace it.
    struct Environment {
        var locate: (AgentCLI) -> URL? = { $0.locate() }
        var helper: URL = AgentChat.helperBinary
        var searchPath: [String] = AgentCLI.searchPath()
        var base: [String: String] = ProcessInfo.processInfo.environment
    }

    private(set) var items: [Item] = []
    var draft = ""
    private(set) var isRunning = false
    /// The agent's edits are on disk but the editor holds changes of its own; `reload()` takes the disk's.
    private(set) var hasUnloadedEdits = false
    var cli: AgentCLI {
        didSet { UserDefaults.standard.set(cli.rawValue, forKey: Self.cliKey) }
    }
    private(set) var sessions: [AgentCLI: String] = [:]

    @ObservationIgnored weak var editor: TimelineEditor?
    @ObservationIgnored var environment = Environment()
    @ObservationIgnored private var process: AgentProcess?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var turnHadText = false
    private static let cliKey = "videoAgent.cli"

    init() {
        cli = UserDefaults.standard.string(forKey: Self.cliKey).flatMap(AgentCLI.init) ?? .claude
    }

    /// Which of the two commands this Mac has.
    var available: [AgentCLI] { AgentCLI.allCases.filter { environment.locate($0) != nil } }
    var canResume: Bool { sessions[cli] != nil }

    /// The `folio` binary to serve the tools: the helper in the app bundle, the CLI beside a SwiftPM build,
    /// or this executable when it is the CLI itself (the same choice `folio connect` makes).
    static var helperBinary: URL {
        let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
        if exe.lastPathComponent == "folio" || exe.lastPathComponent == "folio-cli" { return exe }
        if Bundle.main.bundleURL.pathExtension == "app" { return Bundle.main.bundleURL.appending(path: "Contents/Helpers/folio") }
        return exe.deletingLastPathComponent().appending(path: "folio-cli")
    }

    // MARK: Turns

    func newChat() {
        stop()
        items = []
        sessions = [:]
        hasUnloadedEdits = false
    }

    /// Sends the draft as the next turn.
    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isRunning else { return }
        guard let editor, let project = editor.fileURL else {
            return note("Save the project first (⌘S). The agent works on the project file, so it needs one.", error: true)
        }
        guard let executable = environment.locate(cli) else {
            return note("\(cli.title) isn't installed here. \(cli.installHint)", error: true)
        }
        draft = ""
        items.append(Item(kind: .user, text: text))
        isRunning = true
        hasUnloadedEdits = false
        turnHadText = false
        task = Task { [weak self] in
            await self?.runTurn(text, project: project, executable: executable)
        }
    }

    func stop() {
        process?.stop()
        task?.cancel()
    }

    private func runTurn(_ prompt: String, project: URL, executable: URL) async {
        defer {
            isRunning = false
            process = nil
            task = nil
        }
        guard let editor else { return }
        do {
            try await editor.saveForAgent()
        } catch {
            return note(
                "The project couldn't be saved before the agent started, so nothing was run. \(error.localizedDescription)", error: true)
        }
        let baseline = editor.project
        let command = AgentCommand.make(
            cli: cli, executable: executable, helper: environment.helper, project: project, system: AgentPrompt.system(project: project),
            prompt: prompt, session: sessions[cli])
        let child = AgentProcess(
            command, environment: AgentCommand.environment(for: executable, base: environment.base, searchPath: environment.searchPath))
        process = child
        let (lines, continuation) = AsyncStream<String>.makeStream()
        let which = cli
        let reader = Task { [weak self] in
            var parser = AgentStreamParser(cli: which)
            for await line in lines {
                for event in parser.parse(line) { self?.apply(event, cli: which) }
            }
        }
        do {
            let outcome = try await child.run { continuation.yield($0) }
            continuation.finish()
            await reader.value
            finishRunning()
            if outcome.wasStopped {
                note("Stopped.")
            } else if outcome.status != 0 {
                note(Self.failureText(outcome, cli: which), error: true)
            }
        } catch {
            continuation.finish()
            await reader.value
            finishRunning()
            note("\(which.title) couldn't be started: \(error.localizedDescription)", error: true)
        }
        reloadAfterTurn(baseline: baseline)
    }

    static func failureText(_ outcome: AgentProcess.Outcome, cli: AgentCLI) -> String {
        let detail = outcome.errorText.isEmpty ? "" : "\n" + String(outcome.errorText.suffix(600))
        return
            "\(cli.title) stopped with an error (exit \(outcome.status)). If it asks you to sign in, run \(cli.rawValue) once in Terminal.\(detail)"
    }

    /// Edits made on disk while the person also edited aren't forced on them.
    private func reloadAfterTurn(baseline: Project) {
        guard let editor else { return }
        if editor.project != baseline {
            hasUnloadedEdits = (try? editor.diskDiffers()) ?? false
            if hasUnloadedEdits { note("You edited while the agent worked, so Folio kept your version. Use Reload to take the agent's.") }
            return
        }
        do {
            if try editor.reloadFromDisk() { note("Reloaded the project with the agent's edits. Undo (⌘Z) puts back what you had.") }
        } catch {
            note("The agent's edits couldn't be loaded: \(error.localizedDescription)", error: true)
        }
    }

    /// Takes the project on disk, as one undo step.
    func reload() {
        guard let editor else { return }
        do {
            _ = try editor.reloadFromDisk()
            hasUnloadedEdits = false
        } catch {
            note("The project couldn't be reloaded: \(error.localizedDescription)", error: true)
        }
    }

    // MARK: Transcript

    func apply(_ event: AgentEvent, cli: AgentCLI) {
        switch event {
        case .session(let id): sessions[cli] = id
        case .text(let text):
            turnHadText = true
            items.append(Item(kind: .assistant, text: text))
        case .thinking(let text): items.append(Item(kind: .thinking, text: text))
        case .toolCall(let id, let name, let input):
            items.append(Item(kind: .tool, text: input, title: name, toolID: id, isRunning: true))
        case .toolResult(let id, let text, let isError):
            if let i = items.lastIndex(where: { $0.kind == .tool && $0.toolID == id }) {
                items[i].isRunning = false
                items[i].isError = isError
                if !text.isEmpty { items[i].text += (items[i].text.isEmpty ? "" : "\n→ ") + text }
            }
        case .finished(let isError, let text):
            // Claude repeats its last message as the result; show it only when nothing was said, or it failed.
            if let text, !text.isEmpty, !turnHadText || isError {
                items.append(Item(kind: isError ? .error : .assistant, text: text, isError: isError))
            }
        case .failure(let message):
            items.append(Item(kind: .error, text: message, isError: true))
        }
    }

    private func finishRunning() {
        for i in items.indices where items[i].isRunning { items[i].isRunning = false }
    }

    func note(_ text: String, error: Bool = false) {
        items.append(Item(kind: error ? .error : .note, text: text, isError: error))
    }

    // MARK: Messages

    /// Adds the ruler's range, with its words, to the message.
    func addRange(_ range: TimeRange, project: Project) {
        let block = AgentPrompt.rangeBlock(range, in: project)
        draft += (draft.isEmpty || draft.hasSuffix("\n") ? "" : "\n") + block + "\n"
    }
}
