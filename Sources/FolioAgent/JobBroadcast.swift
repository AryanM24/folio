public import Foundation

/// One agent tool call as the Folio app shows it in the menu bar. The `folio` CLI process
/// posts these as `app.folio.job` distributed notifications; the app listens. The title holds
/// the tool's title and the first input's file name, never a full path.
public nonisolated struct AgentJobEvent: Equatable, Sendable {
    public static let name = Notification.Name("app.folio.job")

    public enum State: String, Sendable { case running, done, failed }

    public var id: String
    public var title: String
    /// 0…1, or `nil` when the tool doesn't report progress.
    public var fraction: Double?
    public var state: State

    public init(id: String, title: String, fraction: Double?, state: State) {
        self.id = id
        self.title = title
        self.fraction = fraction
        self.state = state
    }

    /// `userInfo` as posted: `id`, `title`, `fraction` (-1 when unknown) and `state`.
    public var userInfo: [String: Any] {
        ["id": id, "title": title, "fraction": fraction ?? -1, "state": state.rawValue]
    }

    /// Any process can post this name, so the app trusts nothing: bad shapes are `nil`, text is capped.
    public init?(userInfo: [AnyHashable: Any]?) {
        guard let info = userInfo, let id = info["id"] as? String, !id.isEmpty,
            let title = info["title"] as? String,
            let state = (info["state"] as? String).flatMap(State.init(rawValue:))
        else { return nil }
        let fraction = (info["fraction"] as? Double).flatMap { $0 >= 0 ? min($0, 1) : nil }
        self.init(id: String(id.prefix(64)), title: String(title.prefix(80)), fraction: fraction, state: state)
    }
}

/// Tells the app about one tool call, but only when it reports progress or runs for over a
/// second, and at most 5 times a second. Quick calls never reach the app.
nonisolated final class JobBroadcaster: @unchecked Sendable {
    private let id = UUID().uuidString
    private let title: String
    private let post: @Sendable (AgentJobEvent) -> Void
    private let lock = NSLock()
    private var posted = false
    private var finished = false
    private var last = ContinuousClock.now - .seconds(1)
    private var delayed: Task<Void, Never>?

    init(
        title: String,
        post: @escaping @Sendable (AgentJobEvent) -> Void = {
            DistributedNotificationCenter.default().postNotificationName(
                AgentJobEvent.name, object: nil, userInfo: $0.userInfo, deliverImmediately: true)
        }
    ) {
        self.title = title
        self.post = post
    }

    /// Posts "running" if the call is still going after `delay`.
    func start(after delay: Duration = .seconds(1)) {
        let task = Task { [self] in
            try? await Task.sleep(for: delay)
            send(fraction: nil)
        }
        lock.withLock { delayed = task }
    }

    func progress(_ fraction: Double) { send(fraction: fraction) }

    func finish(failed: Bool) {
        let wasPosted = lock.withLock {
            finished = true
            delayed?.cancel()
            return posted
        }
        if wasPosted { post(AgentJobEvent(id: id, title: title, fraction: nil, state: failed ? .failed : .done)) }
    }

    private func send(fraction: Double?) {
        let go = lock.withLock {
            let now = ContinuousClock.now
            // The delayed "still running" post must not overwrite a real fraction.
            guard !finished, now - last >= .milliseconds(200), fraction != nil || !posted else { return false }
            last = now
            posted = true
            return true
        }
        if go { post(AgentJobEvent(id: id, title: title, fraction: fraction, state: .running)) }
    }

    /// "Convert files – photo.png": the tool's title and the first input's file name.
    static func title(tool: MCPTool, arguments: Arguments) -> String {
        let name = tool.definition["title"]?.string ?? tool.name
        let path = arguments.values["paths"]?.array?.first?.string ?? arguments.values["path"]?.string
        guard let file = path.map({ URL(filePath: $0).lastPathComponent }), !file.isEmpty else { return name }
        return "\(name) – \(file)"
    }
}
