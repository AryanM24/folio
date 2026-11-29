public import Foundation
import Synchronization

/// Exports run one at a time, in the order they were queued. Each has an id, progress, and
/// a cancel that stops it at the next frame and leaves no file. The editor's export queue
/// view and the `folio_video_export` tools share this type; the MCP server keeps one
/// (`shared`) for as long as it runs, so a job outlives the call that started it.
public nonisolated final class ExportQueue: Sendable {
    public static let shared = ExportQueue()

    public enum Status: String, Sendable {
        case waiting, preparing, exporting, canceling, completed, failed, canceled
        public var isFinished: Bool { self == .completed || self == .failed || self == .canceled }
    }

    public struct Job: Sendable, Identifiable, Equatable {
        public let id: String
        public var title: String
        /// The file this job writes.
        public var output: String
        public var status = Status.waiting
        /// 0…1.
        public var progress = 0.0
        /// What it's doing now ("rendering").
        public var message = ""
        public var error: String?
        public var warnings: [String] = []
        /// The finished job's result, as JSON.
        public var result: Data?
        public var queuedAt = Date()
    }

    public struct Outcome: Sendable {
        public var warnings: [String]
        public var result: Data?
        public init(warnings: [String] = [], result: Data? = nil) {
            self.warnings = warnings
            self.result = result
        }
    }

    public typealias Report = @Sendable (_ fraction: Double, _ message: String) -> Void
    public typealias Work = @Sendable (_ report: @escaping Report) async throws -> Outcome

    private struct State {
        var jobs: [Job] = []
        var work: [String: Work] = [:]
        var running: (id: String, task: Task<Void, Never>)?
        var observers: [UUID: @Sendable () -> Void] = [:]
    }
    private let state = Mutex(State())

    public init() {}

    // MARK: Queueing

    /// Adds a job and starts it when the ones before it are done. Returns it as queued.
    @discardableResult
    public func enqueue(title: String, output: URL, work: @escaping Work) -> Job {
        let job = Job(id: "exp-" + UUID().uuidString.prefix(8).lowercased(), title: title, output: output.path(percentEncoded: false))
        state.withLock {
            $0.jobs.append(job)
            $0.work[job.id] = work
        }
        changed()
        startNext()
        return job
    }

    /// Whether an unfinished job will write `path`, so a second one mustn't be given the same name.
    public func reserves(_ path: String) -> Bool {
        state.withLock { $0.jobs.contains { !$0.status.isFinished && $0.output == path } }
    }

    public func jobs() -> [Job] { state.withLock { $0.jobs } }

    public func job(_ id: String) -> Job? { state.withLock { $0.jobs.first { $0.id == id } } }

    /// 1 for the next job to run, or 0 when it isn't waiting.
    public func position(of id: String) -> Int {
        state.withLock { s in
            let waiting = s.jobs.filter { $0.status == .waiting }
            return (waiting.firstIndex { $0.id == id }).map { $0 + 1 } ?? 0
        }
    }

    /// Drops finished jobs from the list.
    public func clearFinished() {
        state.withLock { $0.jobs.removeAll { $0.status.isFinished } }
        changed()
    }

    /// Cancels a waiting job (it never starts) or stops a running one at its next frame.
    /// `false` when it's unknown or already finished.
    @discardableResult
    public func cancel(_ id: String) -> Bool {
        let done = state.withLock { s -> Bool in
            guard let i = s.jobs.firstIndex(where: { $0.id == id }), !s.jobs[i].status.isFinished else { return false }
            if s.jobs[i].status == .waiting {
                s.jobs[i].status = .canceled
                s.work[id] = nil
            } else {
                s.jobs[i].status = .canceling
                if s.running?.id == id { s.running?.task.cancel() }
            }
            return true
        }
        if done { changed() }
        return done
    }

    /// Waits for the job to finish. Cancelling the waiting task cancels the job too.
    public func wait(_ id: String, onProgress: (@Sendable (Job) -> Void)? = nil) async -> Job? {
        await withTaskCancellationHandler {
            while let job = job(id), !job.status.isFinished {
                onProgress?(job)
                try? await Task.sleep(for: .milliseconds(100))
            }
            return job(id)
        } onCancel: {
            cancel(id)
        }
    }

    // MARK: Observing

    /// Calls `handler` after every change, from any thread. Returns a token for `stopObserving`.
    public func observe(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let token = UUID()
        state.withLock { $0.observers[token] = handler }
        return token
    }

    public func stopObserving(_ token: UUID) {
        state.withLock { $0.observers[token] = nil }
    }

    private func changed() {
        let handlers = state.withLock { Array($0.observers.values) }
        for handler in handlers { handler() }
    }

    // MARK: Running

    private func startNext() {
        let next = state.withLock { s -> (String, Work)? in
            guard s.running == nil, let job = s.jobs.first(where: { $0.status == .waiting }), let work = s.work[job.id] else { return nil }
            s.work[job.id] = nil
            let id = job.id
            s.running = (id, Task { await self.run(id, work) })
            if let i = s.jobs.firstIndex(where: { $0.id == id }) { s.jobs[i].status = .preparing }
            return (id, work)
        }
        if next != nil { changed() }
    }

    private func run(_ id: String, _ work: Work) async {
        let report: Report = { [self] fraction, message in
            state.withLock { s in
                guard let i = s.jobs.firstIndex(where: { $0.id == id }), s.jobs[i].status == .preparing || s.jobs[i].status == .exporting
                else {
                    return
                }
                s.jobs[i].progress = max(s.jobs[i].progress, min(1, max(0, fraction)))
                s.jobs[i].message = message
                s.jobs[i].status = message.hasPrefix("preparing") || message.hasPrefix("measuring") ? .preparing : .exporting
            }
            changed()
        }
        var outcome: Outcome?
        var failure: String?
        do {
            outcome = try await work(report)
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
        state.withLock { s in
            if let i = s.jobs.firstIndex(where: { $0.id == id }) {
                if let outcome {
                    s.jobs[i].status = .completed
                    s.jobs[i].progress = 1
                    s.jobs[i].message = "done"
                    s.jobs[i].warnings = outcome.warnings
                    s.jobs[i].result = outcome.result
                } else if let failure, s.jobs[i].status != .canceling {
                    s.jobs[i].status = .failed
                    s.jobs[i].error = failure
                } else {
                    s.jobs[i].status = .canceled
                }
            }
            s.running = nil
        }
        changed()
        startNext()
    }
}
