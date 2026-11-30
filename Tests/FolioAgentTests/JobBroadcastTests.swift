import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import Testing

@testable import FolioAgent

@Suite("Job broadcast", .timeLimit(.minutes(1)))
struct JobBroadcastTests {
    private final class Posts: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [AgentJobEvent] = []
        func add(_ event: AgentJobEvent) { lock.withLock { events.append(event) } }
        var all: [AgentJobEvent] { lock.withLock { events } }
    }

    @Test func eventRoundTripsAndCapsText() {
        let event = AgentJobEvent(id: "1", title: "Convert files – a.png", fraction: 0.5, state: .running)
        #expect(AgentJobEvent(userInfo: event.userInfo) == event)
        let long = AgentJobEvent(userInfo: ["id": "x", "title": String(repeating: "a", count: 500), "fraction": 7.0, "state": "running"])
        #expect(long?.title.count == 80)
        #expect(long?.fraction == 1)
        #expect(AgentJobEvent(userInfo: ["id": "x", "title": "t", "fraction": -1, "state": "running"])?.fraction == nil)
        #expect(AgentJobEvent(userInfo: ["id": "x", "title": "t", "state": "bogus"]) == nil)
        #expect(AgentJobEvent(userInfo: nil) == nil)
    }

    @Test func quickCallsPostNothing() {
        let posts = Posts()
        let job = JobBroadcaster(title: "t", post: posts.add)
        job.start(after: .seconds(30))
        job.finish(failed: false)
        #expect(posts.all.isEmpty)
    }

    @Test func progressIsThrottledAndFinishes() async {
        let posts = Posts()
        let job = JobBroadcaster(title: "t", post: posts.add)
        job.progress(0.1)
        job.progress(0.2)  // within 200 ms of the first
        try? await Task.sleep(for: .milliseconds(250))
        job.progress(0.5)
        job.finish(failed: true)
        #expect(posts.all.map(\.fraction) == [0.1, 0.5, nil])
        #expect(posts.all.last?.state == .failed)
    }

    @Test func slowCallsPostRunningAfterTheDelay() async {
        let posts = Posts()
        let job = JobBroadcaster(title: "t", post: posts.add)
        job.start(after: .milliseconds(50))
        // Wait for the post rather than a fixed time: a busy CI runner can take longer.
        for _ in 0..<100 where posts.all.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
        job.finish(failed: false)
        #expect(posts.all.map(\.state) == [.running, .done])
    }
}
