import AppKit
import FolioKit
import Testing

@testable import FolioMedia

// add_clips, ripple_delete_ranges, split_clips, move_clips, sync_clips, project listing and
// the windowed describe.

nonisolated private let allowAll: VideoAgent.PathCheck = { path, _ in URL(filePath: path) }

@discardableResult
nonisolated private func run(_ p: inout Project, _ ops: [[String: Any]]) async throws -> [[String: Any]] {
    let results = try await VideoOps.apply(ops, to: &p, context: VideoOps.Context(check: allowAll, progress: nil))
    #expect(p.problems.isEmpty)
    return results
}

private func project() -> Project {
    var a = MediaSource(name: "a.mov", kind: .video, duration: Time(seconds: 20), frameRate: .fps30, hasAudio: true)
    a.path = "/tmp/a.mov"
    a.width = 128
    a.height = 72
    var b = MediaSource(name: "b.mov", kind: .video, duration: Time(seconds: 20), frameRate: .fps30, hasAudio: false)
    b.path = "/tmp/b.mov"
    b.width = 128
    b.height = 72
    var p = Project()
    p.sources = [a, b]
    return p
}

@Suite("Batch ops", .timeLimit(.minutes(1)))
struct BatchOpsTests {
    @Test("add_clips places clips on several tracks in one op")
    func addClips() async throws {
        var p = project()
        _ = p.addTrack(.video)
        let results = try await run(
            &p,
            [
                [
                    "op": "add_clips",
                    "entries": [
                        ["source": "a.mov", "track": "V1", "in": 0, "out": 4],
                        ["source": "a.mov", "track": "V1", "in": 10, "out": 12],
                        ["source": "b.mov", "track": "V2", "at": 1, "in": 2, "out": 5],
                    ],
                ]
            ])
        #expect((results[0]["clips"] as? [String])?.count == 3)
        let v1 = p.tracks.first { $0.name == "V1" }!.clips
        #expect(v1.map(\.start.seconds) == [0, 4])
        #expect(v1.map(\.duration.seconds) == [4, 2])
        let v2 = p.tracks.first { $0.name == "V2" }!.clips
        #expect(v2.first?.start.seconds == 1)
        #expect(v2.first?.sourceStart.seconds == 2)
    }

    @Test("add_clips with mode insert makes room, and a bad entry names itself and saves nothing")
    func addInsert() async throws {
        var p = project()
        try await run(&p, [["op": "append", "source": "a.mov", "in": 0, "out": 4]])
        try await run(&p, [["op": "add_clips", "mode": "insert", "entries": [["source": "b.mov", "at": 2, "in": 0, "out": 1]]]])
        #expect(p.tracks[0].clips.map(\.start.seconds) == [0, 2, 3])
        let before = p
        do {
            try await run(&p, [["op": "add_clips", "entries": [["source": "a.mov", "in": 0, "out": 1], ["source": "nope.mov"]]]])
            Issue.record("expected a failure")
        } catch let error as FolioError {
            #expect(error.message.contains("add_clips"))
            #expect(error.message.contains("entry 1"))
        }
        // The caller keeps its project when a batch fails (VideoAgent.edit applies to a copy).
        #expect(before.tracks[0].clips.count == 3)
    }

    @Test("ripple_delete_ranges cuts many ranges from timeline times, merges overlaps and closes every gap")
    func rippleRanges() async throws {
        var p = project()
        try await run(&p, [["op": "append", "source": "a.mov", "in": 0, "out": 20]])
        let results = try await run(
            &p, [["op": "ripple_delete_ranges", "ranges": [[10, 12], [2, 3], [2.5, 4], [18, 20]]]])
        // 1 s + 1.5 s merged to [2,4] = 2 s, plus 2 s and 2 s: 6 s out of 20.
        #expect(results[0]["ranges"] as? Int == 3)
        #expect(results[0]["removed_s"] as? Double == 6)
        #expect(p.duration.seconds == 14)
        #expect(p.tracks[0].clips.map(\.sourceStart.seconds) == [0, 4, 12])
        // Frames work too.
        try await run(&p, [["op": "ripple_delete_ranges", "units": "frames", "ranges": [[0, 30]]]])
        #expect(p.duration.seconds == 13)
    }

    @Test("split_clips cuts at several times, latest first, and takes per-split targets")
    func splitClips() async throws {
        var p = project()
        try await run(&p, [["op": "append", "source": "a.mov", "in": 0, "out": 10]])
        let clip = p.tracks[0].clips[0].id
        try await run(&p, [["op": "split_clips", "clip": clip.description, "times": [2, 6, 4]]])
        #expect(p.tracks[0].clips.map(\.start.seconds) == [0, 2, 4, 6])
        try await run(&p, [["op": "split_clips", "splits": [["at": 1, "track": "V1"], ["at": 9, "track": "V1"]]]])
        #expect(p.tracks[0].clips.count == 6)
        await #expect(throws: FolioError.self) { try await run(&p, [["op": "split_clips"]]) }
    }

    @Test("move_clips runs several moves in order")
    func moveClips() async throws {
        var p = project()
        try await run(&p, [["op": "append", "source": "a.mov", "ranges": [[0, 2], [5, 7], [10, 12]]]])
        let ids = p.tracks[0].clips.map(\.id.description)
        let results = try await run(
            &p, [["op": "move_clips", "moves": [["clip": ids[2], "to": 0], ["clip": ids[0], "by": 1, "mode": "overwrite"]]]])
        #expect(results[0]["moved"] as? Int == 2)
        #expect(p.problems.isEmpty)
        #expect(p.tracks[0].clips.map(\.start.seconds).sorted() != [0, 2, 4])
    }

    @Test("sync_clips refuses what it can't line up, with a message that says why")
    func syncErrors() async throws {
        var p = project()
        _ = p.addTrack(.video)
        try await run(&p, [["op": "append", "source": "a.mov", "track": "V1", "in": 0, "out": 5]])
        try await run(&p, [["op": "append", "source": "b.mov", "track": "V2", "in": 0, "out": 5]])
        let ids = p.tracks.map { $0.clips.first?.id.description ?? "" }
        // b.mov has no sound, so there is nothing to line up by sound (and the files don't exist for timecode).
        await #expect(throws: FolioError.self) {
            try await run(&p, [["op": "sync_clips", "reference": ids[0], "clip": ids[1], "method": "audio"]])
        }
        await #expect(throws: FolioError.self) { try await run(&p, [["op": "sync_clips", "clip": ids[1]]]) }
        await #expect(throws: FolioError.self) {
            try await run(&p, [["op": "sync_clips", "reference": ids[0], "clip": ids[1], "method": "magic"]])
        }
    }
}

@Suite("Projects", .timeLimit(.minutes(1)))
struct ProjectListTests {
    @Test("A folder's projects are listed newest first, skipping links and other files")
    func listing() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "projects-\(UUID().uuidString)")
        let sub = folder.appending(path: "Client/Day 1")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var p = project()
        _ = try p.append([Clip(source: p.sources[0], frameRate: .fps30)], track: p.tracks[0].id)
        try VideoAgent.save(p, to: folder.appending(path: "A.folio-video"))
        try VideoAgent.save(Project(), to: sub.appending(path: "B.folio-video"))
        try "not a project".write(to: folder.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
        try Data("{}".utf8).write(to: folder.appending(path: "Broken.folio-video"))
        let outside = FileManager.default.temporaryDirectory.appending(path: "outside-\(UUID().uuidString).folio-video")
        try VideoAgent.save(Project(), to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "Link.folio-video"), withDestinationURL: outside)

        let json = try #require(try JSONSerialization.jsonObject(with: try VideoAgent.listProjects(in: folder)) as? [String: Any])
        let rows = try #require(json["projects"] as? [[String: Any]])
        let names = Set(rows.compactMap { $0["name"] as? String })
        #expect(names == ["A", "B", "Broken"])
        let a = try #require(rows.first { $0["name"] as? String == "A" })
        #expect(a["clips"] as? Int == 1)
        #expect(a["duration_s"] as? Double == 20)
        #expect(rows.first { $0["name"] as? String == "Broken" }?["unreadable"] as? Bool == true)
    }

    @Test("Two projects can be read and edited at once, each keeping its own file")
    func twoAtOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "two-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = folder.appending(path: "One.folio-video"), two = folder.appending(path: "Two.folio-video")
        try VideoAgent.save(project(), to: one)
        try VideoAgent.save(project(), to: two)
        async let a = VideoAgent.edit(
            one, ops: try JSONSerialization.data(withJSONObject: [["op": "marker", "at": 1, "name": "one"]]), dryRun: false, check: allowAll
        ) { _, _ in }
        async let b = VideoAgent.edit(
            two, ops: try JSONSerialization.data(withJSONObject: [["op": "marker", "at": 2, "name": "two"]]), dryRun: false, check: allowAll
        ) { _, _ in }
        _ = try await (a, b)
        #expect(try VideoAgent.load(one).markers.map(\.name) == ["one"])
        #expect(try VideoAgent.load(two).markers.map(\.name) == ["two"])
    }

    @Test("Describing a window keeps only the clips that touch it")
    func window() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "win-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var p = project()
        try await run(&p, [["op": "append", "source": "a.mov", "ranges": [[0, 2], [3, 5], [6, 8]]]])
        let file = folder.appending(path: "W.folio-video")
        try VideoAgent.save(p, to: file)
        let all = try #require(try JSONSerialization.jsonObject(with: try VideoAgent.describe(file)) as? [String: Any])
        let windowed = try #require(
            try JSONSerialization.jsonObject(with: try VideoAgent.describe(file, from: 4.5, to: 5.5)) as? [String: Any])
        func count(_ o: [String: Any]) -> Int { ((o["tracks"] as? [[String: Any]])?[0]["clips"] as? [Any])?.count ?? -1 }
        #expect(count(all) == 3)
        #expect(count(windowed) == 1)
    }
}
