import Foundation
import Synchronization

/// Runs one `AgentCommand`: writes the prompt to its stdin, hands every stdout line to a
/// callback as it arrives, and can be stopped. The prompt goes in through the pipe and the
/// arguments are an array, so nothing a person types is ever read as shell syntax.
nonisolated final class AgentProcess: Sendable {
    struct Outcome: Sendable, Equatable {
        var status: Int32
        /// The last of what the tool wrote to stderr, for a failure message.
        var errorText: String
        var wasStopped: Bool
    }

    private let command: AgentCommand
    private let environment: [String: String]
    private let state = Mutex(State())

    private struct State {
        var process: Process?
        var stopped = false
    }

    init(_ command: AgentCommand, environment: [String: String]) {
        self.command = command
        self.environment = environment
    }

    /// Starts the tool and returns when it exits. Cancelling the calling task stops it.
    func run(onLine: @escaping @Sendable (String) -> Void) async throws -> Outcome {
        let process = Process()
        process.executableURL = command.executable
        process.arguments = command.arguments
        try FileManager.default.createDirectory(at: command.directory, withIntermediateDirectories: true)
        process.currentDirectoryURL = command.directory
        process.environment = environment
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        // Output arrives through readability handlers, so a helper process that keeps the pipe open
        // after the tool itself is gone can't hold the turn up: a short grace period after exit ends it.
        let (done, finish) = AsyncStream<Void>.makeStream()
        let pending = Mutex(Data())
        let tail = Mutex(Data())
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                finish.yield()
                return
            }
            for line in pending.withLock({ Self.lines(adding: chunk, to: &$0) }) { onLine(line) }
        }
        errors.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { return handle.readabilityHandler = nil }
            tail.withLock {
                $0.append(chunk)
                if $0.count > 8000 { $0 = $0.suffix(8000) }
            }
        }
        process.terminationHandler = { _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { finish.yield() }
        }
        try process.run()
        state.withLock { $0.process = process }

        let prompt = Data(command.stdin.utf8)
        let writer = Task.detached {
            // A tool that exits before reading everything closes the pipe: that's its answer, not an error here.
            try? input.fileHandleForWriting.write(contentsOf: prompt)
            try? input.fileHandleForWriting.close()
        }
        await withTaskCancellationHandler {
            for await _ in done { break }
        } onCancel: {
            self.stop()
        }
        if Task.isCancelled { stop() }
        process.waitUntilExit()
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        _ = await writer.result
        if let last = pending.withLock({ String(data: $0, encoding: .utf8) }), !last.isEmpty { onLine(last) }
        let stopped = state.withLock { s -> Bool in
            s.process = nil
            return s.stopped
        }
        let text = tail.withLock { String(decoding: $0, as: UTF8.self) }
        return Outcome(
            status: process.terminationStatus, errorText: text.trimmingCharacters(in: .whitespacesAndNewlines), wasStopped: stopped)
    }

    /// Adds `chunk` to the partial line in `buffer` and returns the lines it completed. A partial line past 1 MB is
    /// returned as a line of its own, so a tool that never writes a newline can't grow the buffer without bound.
    static func lines(adding chunk: Data, to buffer: inout Data) -> [String] {
        buffer.append(chunk)
        var out: [String] = []
        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: 0x0A) {
            out.append(String(decoding: buffer[start..<newline], as: UTF8.self))
            start = buffer.index(after: newline)
        }
        // Trim once per chunk, not once per line.
        buffer = Data(buffer[start...])
        if buffer.count > 1_000_000 {
            out.append(String(decoding: buffer, as: UTF8.self))
            buffer = Data()
        }
        return out
    }

    /// Interrupts the tool (the way Ctrl-C does), and ends it if it hasn't gone after two seconds.
    func stop() {
        let process = state.withLock { s -> Process? in
            s.stopped = true
            return s.process
        }
        guard let process, process.isRunning else { return }
        process.interrupt()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
    }
}
