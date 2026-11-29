import AVFoundation
import FolioKit
import Synchronization
import Testing

@testable import FolioMedia

private final class Gate: Sendable {
    private let state = Mutex<[CheckedContinuation<Void, Never>]>([])
    private let open = Mutex(false)

    func wait() async {
        await withCheckedContinuation { continuation in
            if open.withLock({ $0 }) { continuation.resume() } else { state.withLock { $0.append(continuation) } }
        }
    }

    func release() {
        open.withLock { $0 = true }
        for continuation in state.withLock({
            let all = $0; $0 = []; return all
        }) { continuation.resume() }
    }
}

@Suite("Export queue", .timeLimit(.minutes(1)))
struct ExportQueueTests {
    @Test("Jobs run one at a time in order, with progress and a result")
    func order() async throws {
        let queue = ExportQueue()
        let gate = Gate()
        let log = Mutex<[String]>([])
        let first = queue.enqueue(title: "one", output: URL(filePath: "/tmp/one.mp4")) { report in
            log.withLock { $0.append("one start") }
            report(0.5, "rendering")
            await gate.wait()
            log.withLock { $0.append("one end") }
            return ExportQueue.Outcome(warnings: ["careful"], result: Data(#"{"ok":1}"#.utf8))
        }
        let second = queue.enqueue(title: "two", output: URL(filePath: "/tmp/two.mp4")) { _ in
            log.withLock { $0.append("two") }
            return ExportQueue.Outcome()
        }
        #expect(queue.position(of: second.id) == 1)
        #expect(queue.reserves("/tmp/two.mp4") && !queue.reserves("/tmp/three.mp4"))
        for _ in 0..<100 where queue.job(first.id)?.progress != 0.5 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(queue.job(first.id)?.status == .exporting && queue.job(first.id)?.progress == 0.5)
        #expect(queue.job(second.id)?.status == .waiting)
        gate.release()
        let done = try #require(await queue.wait(second.id))
        #expect(done.status == .completed && done.progress == 1)
        let one = try #require(queue.job(first.id))
        #expect(one.status == .completed && one.warnings == ["careful"] && one.result == Data(#"{"ok":1}"#.utf8))
        #expect(log.withLock { $0 } == ["one start", "one end", "two"])
        #expect(!queue.reserves("/tmp/two.mp4"))
        queue.clearFinished()
        #expect(queue.jobs().isEmpty)
    }

    @Test("Cancel removes a waiting job and stops a running one; a failure keeps its message")
    func cancelAndFail() async throws {
        let queue = ExportQueue()
        let running = queue.enqueue(title: "run", output: URL(filePath: "/tmp/a.mp4")) { _ in
            while true {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let waiting = queue.enqueue(title: "wait", output: URL(filePath: "/tmp/b.mp4")) { _ in ExportQueue.Outcome() }
        let broken = queue.enqueue(title: "broken", output: URL(filePath: "/tmp/c.mp4")) { _ in throw FolioError("disk full") }
        #expect(queue.cancel(waiting.id))
        #expect(queue.job(waiting.id)?.status == .canceled)
        #expect(queue.cancel(running.id))
        #expect(queue.job(running.id)?.status == .canceling)
        let failed = try #require(await queue.wait(broken.id))
        #expect(failed.status == .failed && failed.error == "disk full")
        #expect(queue.job(running.id)?.status == .canceled)
        #expect(queue.cancel(running.id) == false && queue.cancel("nope") == false)
    }

    @Test("A queued render of a real project writes the movie and reports through the agent")
    func renderJob() async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try await TestMedia.video(in: folder, seconds: 1, width: 160, height: 90)
        let project = folder.appending(path: "cut.folio-video")
        _ = try await VideoAgent.create(project, sources: [video], request: Data())
        let queue = ExportQueue()
        let request = Data(#"{"codec":"h264","resolution":"720p"}"#.utf8)
        let started = try #require(
            try JSONSerialization.jsonObject(with: try VideoAgent.queueRender(project, to: nil, request: request, queue: queue))
                as? [String: Any])
        let id = try #require(started["job_id"] as? String)
        // A second default-named render doesn't collide with the first.
        let other = try #require(
            try JSONSerialization.jsonObject(with: try VideoAgent.queueRender(project, to: nil, request: request, queue: queue))
                as? [String: Any])
        #expect(other["output"] as? String != started["output"] as? String)
        let job = try #require(await queue.wait(id))
        #expect(job.status == .completed)
        let output = URL(filePath: job.output)
        let track = try #require(try await AVURLAsset(url: output).loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        #expect(size == CGSize(width: 1280, height: 720))
        let listed = try #require(
            try JSONSerialization.jsonObject(with: try VideoAgent.exportJobs(id: nil, queue: queue)) as? [String: Any])
        #expect((listed["jobs"] as? [[String: Any]])?.count == 2)
        _ = await queue.wait(try #require(other["job_id"] as? String))
    }
}
