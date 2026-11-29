import FolioAgent
import FolioKit
import Foundation
import SwiftUI

/// Everything running right now: conversions, tool runs, update downloads, and tool calls
/// agents make through the `folio` CLI (those arrive as `app.folio.job` notifications).
/// The menu-bar icon and the shelf's "Running" row read it.
@Observable
final class JobCenter {
    static let shared = JobCenter()
    /// An agent that dies mid-call never says "done", so its job expires this long after its last post.
    static let agentTimeout = Duration.seconds(600)
    static let agentLimit = 20

    struct Job: Identifiable {
        enum Source { case app, agent }
        let id: String
        var title: String
        /// 0…1, or `nil` when it can't say how far along it is.
        var fraction: Double?
        var source: Source
        var cancel: (() -> Void)?
    }

    private(set) var jobs: [Job] = []
    @ObservationIgnored private var expiries: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var listening = false

    /// The mean of the jobs that know their progress; `nil` when none do (or nothing runs).
    var overall: Double? { Self.overall(jobs.map(\.fraction)) }

    nonisolated static func overall(_ fractions: [Double?]) -> Double? {
        let known = fractions.compactMap(\.self)
        return known.isEmpty ? nil : min(max(known.reduce(0, +) / Double(known.count), 0), 1)
    }

    // MARK: App jobs

    /// Adds a running job and returns its id for `update` and `end`.
    @discardableResult
    func begin(_ title: String, cancel: (() -> Void)? = nil) -> String {
        let id = UUID().uuidString
        jobs.append(Job(id: id, title: title, fraction: nil, source: .app, cancel: cancel))
        return id
    }

    func update(_ id: String, fraction: Double?) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].fraction = fraction.map { min(max($0, 0), 1) }
    }

    func setCancel(_ id: String, _ cancel: @escaping () -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].cancel = cancel
    }

    func end(_ id: String) {
        expiries.removeValue(forKey: id)?.cancel()
        jobs.removeAll { $0.id == id }
    }

    func cancel(_ id: String) { jobs.first { $0.id == id }?.cancel?() }

    // MARK: Agent jobs

    /// Starts listening for the CLI's `app.folio.job` notifications.
    func listen() {
        guard !listening else { return }
        listening = true
        DistributedNotificationCenter.default().addObserver(forName: AgentJobEvent.name, object: nil, queue: .main) { note in
            guard let event = AgentJobEvent(userInfo: note.userInfo) else { return }
            MainActor.assumeIsolated { JobCenter.shared.apply(event) }
        }
    }

    func apply(_ event: AgentJobEvent) {
        // The prefix keeps an agent from ending an app job by guessing its id.
        let id = "agent:" + event.id
        guard event.state == .running else { return end(id) }
        if let i = jobs.firstIndex(where: { $0.id == id }) {
            jobs[i].fraction = event.fraction
            jobs[i].title = event.title
        } else {
            guard jobs.count(where: { $0.source == .agent }) < Self.agentLimit else { return }
            jobs.append(Job(id: id, title: event.title, fraction: event.fraction, source: .agent))
        }
        expiries[id]?.cancel()
        expiries[id] = Task { [weak self] in
            try? await Task.sleep(for: Self.agentTimeout)
            if !Task.isCancelled { self?.end(id) }
        }
    }
}

/// The shelf's "Running" row: each job with a progress bar, and Cancel where it can be stopped.
struct RunningRow: View {
    var center: JobCenter = .shared

    var body: some View {
        if !center.jobs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Running")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Hero.muted)
                ForEach(center.jobs) { job in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(job.source == .agent ? "Agent: \(job.title)" : job.title)
                                .font(.system(size: 13))
                                .foregroundStyle(Hero.foreground)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            ProgressView(value: job.fraction)
                                .progressViewStyle(.linear)
                                .accessibilityLabel(job.title)
                        }
                        if job.cancel != nil {
                            Button("Cancel") { center.cancel(job.id) }
                                .buttonStyle(.hero(.ghost, size: .sm))
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }
}
