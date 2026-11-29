import AppKit
import Testing

@testable import FolioMedia

// Capture: everything that runs without a microphone, camera or screen permission. The
// recorders themselves need hardware and a person to grant access, so they're covered by
// the manual checklist in docs/editors/video.md instead.

nonisolated private let second = Time(value: 1, timescale: 1)

/// V1: three butted 2 s colour clips; A1 empty; at 30 fps.
nonisolated private func storyline() throws -> Project {
    var p = Project()
    let clips = [RGBA.black, RGBA.white, RGBA.green].map { Clip(content: .color($0), duration: second * 2) }
    try p.append(clips, track: p.tracks[0].id)
    return p
}

nonisolated private func take(_ kind: MediaSource.Kind, seconds: Int64, width: Int? = nil, height: Int? = nil) -> MediaSource {
    var s = MediaSource(name: "take", kind: kind, duration: second * seconds, hasAudio: true)
    s.width = width
    s.height = height
    return s
}

@Suite("Recording files and state")
struct CaptureFilesTests {
    @Test func namesFollowKindAndTime() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let date = Date(timeIntervalSince1970: 1_764_338_602)  // 2025-11-28 14:03:22 UTC
        #expect(RecordingFiles.name(for: .voiceOver, at: date, timeZone: utc) == "Voice-over 2025-11-28 at 14.03.22")
        #expect(RecordingFiles.name(for: .screen, at: date, timeZone: utc) == "Screen recording 2025-11-28 at 14.03.22")
        #expect(RecordingFiles.folder.path.hasSuffix("/Movies/Folio Recordings"))
    }

    @Test func newTakesNeverOverwrite() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("capture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let date = Date(timeIntervalSince1970: 0)
        let utc = try #require(TimeZone(identifier: "UTC"))
        let first = try RecordingFiles.newURL(for: .voiceOver, at: date, in: folder, timeZone: utc)
        #expect(first.lastPathComponent == "Voice-over 1970-01-01 at 00.00.00.caf")
        try Data().write(to: first)
        let second = try RecordingFiles.newURL(for: .voiceOver, at: date, in: folder, timeZone: utc)
        #expect(second.lastPathComponent == "Voice-over 1970-01-01 at 00.00.00 2.caf")
        let movie = try RecordingFiles.newURL(for: .camera, at: date, in: folder, timeZone: utc)
        #expect(movie.pathExtension == "mov")
        #expect(RecordingFiles.cursorLogURL(for: movie).lastPathComponent == "Camera 1970-01-01 at 00.00.00.cursor.json")
    }

    @Test func takesWaitForTheirProjectToOpenAgain() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("folio-pending-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let list = dir.appendingPathComponent(".pending.json")
        let a = dir.appendingPathComponent("A.folioproj"), b = dir.appendingPathComponent("B.folioproj")
        let take1 = dir.appendingPathComponent("Take 1.mov"), take2 = dir.appendingPathComponent("Take 2.mov")
        let gone = dir.appendingPathComponent("Deleted.mov")
        try PendingRecordings.add(take1, for: a, file: list)
        try PendingRecordings.add(gone, for: a, file: list)
        try PendingRecordings.add(take2, for: b, file: list)
        try Data().write(to: take1)
        try Data().write(to: take2)

        #expect(PendingRecordings.take(for: a, file: list).map(\.lastPathComponent) == ["Take 1.mov"])
        #expect(PendingRecordings.take(for: a, file: list).isEmpty, "taken once")
        #expect(PendingRecordings.take(for: b, file: list).map(\.lastPathComponent) == ["Take 2.mov"])
        #expect(!FileManager.default.fileExists(atPath: list.path))
    }

    @Test func anAreaIsMeasuredFromItsDisplaysTopLeft() {
        // Main 1440×900 at the origin; a second 1920×1080 display to its right, bottoms aligned.
        let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let drag = CGRect(x: 1540, y: 80, width: 800, height: 600)
        #expect(ScreenArea.sourceRect(drag, screen: second) == CGRect(x: 100, y: 400, width: 800, height: 600))
        #expect(ScreenArea.global(drag, mainHeight: 900) == CGRect(x: 1540, y: 220, width: 800, height: 600))
        // Dragged past the edge: only the part on the display.
        let past = CGRect(x: 1400, y: 980, width: 200, height: 200)
        #expect(ScreenArea.sourceRect(past, screen: second) == CGRect(x: 0, y: 0, width: 160, height: 100))
    }

    @Test func aChosenDeviceThatsGoneFallsBackToTheDefault() {
        #expect(CaptureDevices.resolve("usb-mic", among: ["built-in", "usb-mic"]) == "usb-mic")
        #expect(CaptureDevices.resolve("usb-mic", among: ["built-in"]) == nil)
        #expect(CaptureDevices.resolve(nil, among: ["built-in"]) == nil)
    }

    @Test func stateMachineRunsInOrderAndIgnoresTheRest() {
        var s = CaptureState.ready
        s.handle(.stop)
        s.handle(.tick)
        #expect(s == .ready)
        s.handle(.start(countdown: 3))
        #expect(s == .countdown(3) && s.isBusy)
        s.handle(.stop)  // can't stop before it starts
        #expect(s == .countdown(3))
        s.handle(.tick)
        s.handle(.tick)
        #expect(s == .countdown(1))
        s.handle(.tick)
        #expect(s == .recording)
        s.handle(.cancel)  // too late to cancel
        s.handle(.stop)
        #expect(s == .finishing)
        s.handle(.finished)
        #expect(s == .done && !s.isBusy)

        var c = CaptureState.ready
        c.handle(.start(countdown: 3))
        c.handle(.cancel)
        #expect(c == .ready)
        c.handle(.start(countdown: 0))
        #expect(c == .recording)
        c.handle(.failed("nope"))
        #expect(c == .failed("nope"))
        c.handle(.start(countdown: 1))
        #expect(c == .countdown(1))
    }

    @Test func latencyIsWholeFramesAndBounded() {
        #expect(RecordingLatency.trim(inputLatency: 0.034, rate: .fps30) == FrameRate.fps30.frameDuration)
        #expect(RecordingLatency.trim(inputLatency: 0.004, rate: .fps30) == .zero)
        #expect(RecordingLatency.trim(inputLatency: -1, rate: .fps30) == .zero)
        #expect(RecordingLatency.trim(inputLatency: 9, rate: .fps30) == Time(value: 1, timescale: 2))
        #expect(FrameRate.fps23_976.isOnFrame(RecordingLatency.trim(inputLatency: 0.07, rate: .fps23_976)))
    }

    @Test func meterUsesDecibels() {
        #expect(LevelMeter.level(rms: 0) == 0)
        #expect(LevelMeter.level(rms: 1) == 1)
        #expect(LevelMeter.level(rms: 0.0001) == 0)
        #expect(abs(LevelMeter.level(rms: 0.0316) - 0.5) < 0.01)
    }

    @Test func permissionMessageSaysWhereToFixIt() {
        let m = CapturePermission.denied("Microphone").localizedDescription
        #expect(m.contains("the microphone") && m.contains("Privacy & Security › Microphone"))
    }
}

@Suite("Pointer log and auto zoom")
struct CursorLogTests {
    private func log(_ samples: [CursorLog.Sample]) -> CursorLog {
        CursorLog(area: .init(width: 1000, height: 500), samples: samples)
    }

    @Test func formatIsStableJSON() throws {
        let original = log([.init(t: 0.5, x: 10, y: 20), .init(t: 1, x: 30, y: 40, click: .left)])
        let json = try #require(String(data: try original.encoded(), encoding: .utf8))
        #expect(json.contains("\"version\":1"))
        #expect(json.contains("\"area\":{\"height\":500,\"width\":1000}"))
        #expect(json.contains("{\"click\":\"left\",\"t"))
        // A move has no click key at all.
        #expect(json.contains("{\"t\":0.5,\"x\":10,\"y\":20}"))
        #expect(try CursorLog.decode(try original.encoded()) == original)

        var newer = original
        newer.version = CursorLog.currentVersion + 1
        #expect(throws: (any Error).self) { try CursorLog.decode(try newer.encoded()) }
        #expect(original.normalized(original.samples[1]) == Vec2(x: 0.03, y: 0.08))
    }

    @Test func smoothingCalmsShakeButKeepsClicksAndTimes() {
        // A pointer shaking ±20 pt around x = 500 at 60 Hz, with one click.
        var samples = (0..<120).map { i in CursorLog.Sample(t: Double(i) / 60, x: 500 + (i % 2 == 0 ? 20 : -20), y: 250) }
        samples[10].click = .left
        let l = log(samples)
        #expect(l.smoothed(strength: 0) == samples)
        let smooth = l.smoothed(strength: 0.5)
        #expect(smooth.map(\.t) == samples.map(\.t))
        #expect(smooth[10].x == samples[10].x && smooth[10].click == .left)
        let late = smooth[100...].map { abs($0.x - 500) }
        #expect(late.allSatisfy { $0 < 5 })
        // Stronger smoothing calms it more.
        let stronger = l.smoothed(strength: 1)[100...].map { abs($0.x - 500) }
        #expect(stronger.max()! < late.max()!)
    }

    @Test func noClicksMeansNoZoom() {
        let keys = AutoZoom.keyframes(for: log([.init(t: 1, x: 1, y: 1)]), rate: .fps30)
        #expect(!keys.scale.isAnimated && !keys.position.isAnimated)
    }

    @Test func oneClickZoomsInHoldsAndReturns() {
        let keys = AutoZoom.keyframes(for: log([.init(t: 2, x: 750, y: 250, click: .left)]), rate: .fps30)
        let o = AutoZoom.Options()
        #expect(keys.scale.value(at: .zero) == 1)
        #expect(keys.scale.value(at: Time(seconds: 2)) == o.scale)
        #expect(keys.scale.value(at: Time(seconds: 2 + o.hold)) == o.scale)
        #expect(keys.scale.value(at: Time(seconds: 6)) == 1)
        // The click is right of centre: the picture moves left, but never so far an edge shows.
        let p = keys.position.value(at: Time(seconds: 2.5))
        #expect(abs(p.x + (o.scale - 1) / 2) < 1e-9 && abs(p.y) < 1e-9)
        #expect(keys.scale.keys.allSatisfy { FrameRate.fps30.isOnFrame($0.time) })
    }

    @Test func clicksCloseTogetherShareOneZoom() {
        let near = AutoZoom.keyframes(
            for: log([.init(t: 2, x: 500, y: 250, click: .left), .init(t: 3, x: 400, y: 250, click: .left)]), rate: .fps30)
        #expect(near.scale.value(at: Time(seconds: 2.5)) == AutoZoom.Options().scale)
        let far = AutoZoom.keyframes(
            for: log([.init(t: 2, x: 500, y: 250, click: .left), .init(t: 10, x: 500, y: 250, click: .right)]), rate: .fps30)
        #expect(far.scale.value(at: Time(seconds: 6)) == 1)
        #expect(far.scale.value(at: Time(seconds: 10)) == AutoZoom.Options().scale)
    }

    @Test func trimShiftsKeysIntoClipTime() {
        let keys = AutoZoom.keyframes(for: log([.init(t: 2, x: 500, y: 250, click: .left)]), trim: second, rate: .fps30)
        #expect(keys.scale.value(at: second) == AutoZoom.Options().scale)
    }
}

@Suite("Placing a recording")
struct RecordingPlacementTests {
    @Test func voiceOverGoesOnAFreeAudioTrackWithoutMovingAnything() throws {
        var p = try storyline()
        let before = p.tracks[0]
        let trim = FrameRate.fps30.frameDuration * 2
        let id = try p.placeRecording(take(.audio, seconds: 4), kind: .voiceOver, at: second, trim: trim)
        let (t, i) = try #require(p.location(of: id))
        let clip = p.tracks[t].clips[i]
        #expect(p.tracks[t].kind == .audio && t == 1)
        #expect(clip.start == second && clip.sourceStart == trim)
        #expect(clip.duration == second * 4 - trim)
        #expect(p.tracks[0] == before)
        #expect(p.sources.count == 1)

        // A second take over the first gets its own track.
        let again = try p.placeRecording(take(.audio, seconds: 2), kind: .voiceOver, at: second * 2)
        let (t2, _) = try #require(p.location(of: again))
        #expect(t2 != t && p.tracks[t2].kind == .audio)
        #expect(p.tracks[t].clips.count == 1)
    }

    @Test func screenRecordingIsInsertedAtThePlayhead() throws {
        var p = try storyline()
        let id = try p.placeRecording(take(.video, seconds: 3), kind: .screen, at: second * 2)
        let (t, i) = try #require(p.location(of: id))
        #expect(t == 0 && p.tracks[0].clips[i].start == second * 2)
        #expect(p.duration == second * 9)
        #expect(p.tracks[0].clips.last?.start == second * 7)
    }

    @Test func cameraIsARoundInsetOverPicture() throws {
        var p = try storyline()
        let id = try p.placeRecording(take(.video, seconds: 1, width: 1920, height: 1080), kind: .camera, at: second)
        let (t, i) = try #require(p.location(of: id))
        let clip = p.tracks[t].clips[i]
        #expect(t > 1 && p.tracks[t].kind == .video)
        #expect(clip.transform.mask == .ellipse)
        #expect(clip.transform.crop.value.left == 0.21875 && clip.transform.crop.value.top == 0)
        #expect(p.duration == second * 6)

        // With nothing under the playhead, it's the main picture instead.
        var empty = Project()
        let solo = try empty.placeRecording(take(.video, seconds: 1), kind: .camera, at: .zero)
        #expect(empty.location(of: solo)?.0 == 0)
        #expect(empty.clip(solo)?.transform.mask == nil)
    }

    @Test func trimNeverEatsTheWholeTake() throws {
        var p = Project()
        let id = try p.placeRecording(take(.audio, seconds: 1), kind: .voiceOver, at: .zero, trim: second * 5)
        let clip = try #require(p.clip(id))
        #expect(clip.duration == p.frameRate.frameDuration)
    }

    @Test func editorTurnsOnTheRecordMenu() {
        let editor = TimelineEditor(store: ProjectStore(project: Project()))
        editor.livePreview = false
        #expect(editor.onRecord == nil)
        editor.enableRecording()
        #expect(editor.onRecord != nil)
    }
}
