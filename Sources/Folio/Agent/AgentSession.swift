import AppKit
import FolioKit

/// One editor window's conversation with the agent. Each request saves the document, runs the
/// bundled Mastra agent with the person's Node, streams its reply, then reloads the file if the
/// agent changed it. The file before the run is kept so the change can be undone.
@Observable
final class AgentSession {
    struct Message: Identifiable {
        enum Role { case user, assistant }
        let id = UUID()
        let role: Role
        var text: String
        var tools: [String] = []
        var failed = false
    }

    let url: URL?
    @ObservationIgnored weak var window: NSWindow?

    private(set) var messages: [Message] = []
    private(set) var running = false
    /// The last run changed the file; `undo()` puts the old copy back.
    private(set) var changed = false
    /// Why the agent can't run yet (no Node, no key, no CLI), or nil when it can.
    private(set) var blocker: String?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var backup: URL?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private let log = Log.make("Agent")

    init(url: URL?) { self.url = url }

    var fileName: String { url?.lastPathComponent ?? "this file" }

    /// Checks Node, the key or the CLI for the chosen provider.
    func check() async {
        let found = await AgentEnvironment.find()
        let provider = AgentProvider.current
        blocker =
            if Self.script == nil {
                "This copy of Folio was built without the agent."
            } else if provider.kind != .cli, found.node == nil {
                "The agent runs on Node.js. Install it from nodejs.org or with Homebrew (brew install node), then try again."
            } else if provider.kind == .key, provider.apiKey == nil {
                "Add your \(provider.title) API key to start."
            } else if let command = provider.command, found.tools[command] == nil {
                "\(provider.title) isn't installed, or isn't on your PATH. Install it, or pick another provider."
            } else if provider.kind == .cli, found.node == nil {
                "The agent runs on Node.js. Install it from nodejs.org or with Homebrew (brew install node), then try again."
            } else {
                nil
            }
    }

    func clear() {
        guard !running else { return }
        messages = []
        changed = false
    }

    func send(_ prompt: String) {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !running else { return }
        guard let url else {
            messages.append(Message(role: .assistant, text: "Save this file first, then ask again.", failed: true))
            return
        }
        let history = messages.filter { !$0.failed && !$0.text.isEmpty }.suffix(12).map {
            ["role": $0.role == .user ? "user" : "assistant", "content": $0.text]
        }
        messages.append(Message(role: .user, text: prompt))
        messages.append(Message(role: .assistant, text: ""))
        running = true
        changed = false
        stopped = false
        Task {
            do {
                try await saveDocument()
                let before = Self.fingerprint(url)
                backup = Self.keepCopy(of: url)
                try await run(prompt: prompt, history: Array(history), file: url)
                if Self.fingerprint(url) != before {
                    changed = true
                    reloadDocument()
                }
            } catch is CancellationError {
                append(text: messages.last?.text.isEmpty == true ? "Stopped." : "")
            } catch {
                fail(error.localizedDescription)
            }
            running = false
            process = nil
        }
    }

    func stop() {
        stopped = true
        process?.terminate()
    }

    /// Puts the file back the way it was before the last request.
    func undo() {
        guard let url, changed else { return }
        guard let backup else { return fail("This file is too large to keep a copy of, so the change can't be undone here.") }
        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: backup, options: .usingNewMetadataOnly)
            self.backup = nil
            changed = false
            reloadDocument()
            messages.append(Message(role: .assistant, text: "Undid the change to \(fileName)."))
        } catch {
            fail("Couldn't undo: \(error.localizedDescription)")
        }
    }

    // MARK: Running

    static var script: URL? {
        Bundle.main.url(forResource: "folio-agent", withExtension: "mjs", subdirectory: "Agent")
    }

    private func run(prompt: String, history: [[String: String]], file: URL) async throws {
        let found = await AgentEnvironment.find()
        let provider = AgentProvider.current
        guard let script = Self.script, let node = found.node else { throw FolioError("Node.js isn't installed.") }
        var request: [String: Any] = [
            "prompt": prompt, "history": history, "file": file.path(percentEncoded: false),
            "provider": provider.rawValue, "model": provider.model,
        ]
        if let helper = Bundle.main.url(forAuxiliaryExecutable: "folio") ?? Self.helper {
            request["folio"] = helper.path(percentEncoded: false)
        }
        if let command = provider.command {
            guard let cli = found.tools[command] else { throw FolioError("\(provider.title) isn't installed.") }
            request["cli"] = cli
        }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = found.path
        if let variable = provider.keyVariable {
            guard let key = provider.apiKey else { throw FolioError("Add your \(provider.title) API key first.") }
            environment[variable] = key
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [script.path(percentEncoded: false)]
        process.environment = environment
        process.currentDirectoryURL = file.deletingLastPathComponent()
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        self.process = process
        log.info("Agent started with \(provider.rawValue, privacy: .public)")
        let data = try JSONSerialization.data(withJSONObject: request)
        try input.fileHandleForWriting.write(contentsOf: data)
        try input.fileHandleForWriting.close()

        for try await line in output.fileHandleForReading.bytes.lines {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            switch event["type"] as? String {
            case "text": append(text: event["text"] as? String ?? "")
            case "tool": append(tool: event["name"] as? String ?? "tool")
            case "error": fail(event["message"] as? String ?? "Something went wrong")
            default: break
            }
        }
        process.waitUntilExit()
        if stopped { throw CancellationError() }
    }

    /// Folio's own helper in a development build, which isn't bundled.
    private static var helper: URL? {
        let url = Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "folio-cli")
        return url.flatMap { FileManager.default.isExecutableFile(atPath: $0.path(percentEncoded: false)) ? $0 : nil }
    }

    private func append(text: String) {
        guard !text.isEmpty, let last = messages.indices.last else { return }
        messages[last].text += text
    }

    private func append(tool: String) {
        guard let last = messages.indices.last else { return }
        messages[last].tools.append(tool)
    }

    private func fail(_ message: String) {
        guard let last = messages.indices.last, messages[last].role == .assistant else {
            messages.append(Message(role: .assistant, text: message, failed: true))
            return
        }
        if messages[last].text.isEmpty {
            messages[last].text = message
            messages[last].failed = true
        } else {
            messages.append(Message(role: .assistant, text: message, failed: true))
        }
    }

    // MARK: The document

    private var document: NSDocument? {
        window.flatMap { NSDocumentController.shared.document(for: $0) }
    }

    /// Writes unsaved edits first, so the agent reads what's on screen.
    private func saveDocument() async throws {
        guard let document, document.isDocumentEdited, let url = document.fileURL, let type = document.fileType else { return }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            document.save(to: url, ofType: type, for: .saveOperation) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
    }

    /// Files up to this size are copied before each request, for Undo.
    nonisolated static let copyLimit = 200 * 1024 * 1024

    /// Size and modification date: enough to tell whether the agent wrote the file.
    nonisolated static func fingerprint(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return "\(values?.fileSize ?? -1)-\(values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)"
    }

    /// A copy of the file as it was, or nil for folders and very large files.
    nonisolated static func keepCopy(of url: URL) -> URL? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values?.isRegularFile == true, (values?.fileSize ?? .max) <= copyLimit else { return nil }
        let copy = FileManager.default.temporaryDirectory.appending(path: "Folio Agent/\(UUID().uuidString)/\(url.lastPathComponent)")
        do {
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: copy)
            return copy
        } catch {
            return nil
        }
    }

    private func reloadDocument() {
        guard let document, let url = document.fileURL, let type = document.fileType else { return }
        do {
            try document.revert(toContentsOf: url, ofType: type)
        } catch {
            log.error("Couldn't reload after the agent: \(error.localizedDescription, privacy: .public)")
        }
    }
}
