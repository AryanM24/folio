import AVFoundation
import AppKit
import FolioKit
import ImageIO
import Testing

@testable import FolioMedia

// Timelines, layouts, markers, tracks, clip properties, multicam and history: the model
// edits, the ops that drive them, and the files they write.

nonisolated private let allowAll: VideoAgent.PathCheck = { path, _ in URL(filePath: path) }

private func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
private func object(_ data: Data) throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]) }

/// Applies ops to an in-memory project and checks it is still healthy.
@discardableResult
nonisolated private func run(_ p: inout Project, _ ops: [[String: Any]]) async throws -> [[String: Any]] {
    let results = try await VideoOps.apply(ops, to: &p, context: VideoOps.Context(check: allowAll, progress: nil))
    #expect(p.problems.isEmpty)
    return results
}

/// Two 10 s clips (a 2:1 and a 4:3 picture) on V1 and V2, plus a sound-only source.
private func twoClips() -> (project: Project, a: ClipID, b: ClipID) {
    var p = Project()
    var wide = MediaSource(name: "wide.mov", kind: .video, duration: Time(seconds: 10), frameRate: .fps30, hasAudio: true)
    wide.width = 128
    wide.height = 64
    var tall = MediaSource(name: "tall.mov", kind: .video, duration: Time(seconds: 10), frameRate: .fps30, hasAudio: false)
    tall.width = 96
    tall.height = 72
    p.sources = [wide, tall]
    let v2 = p.addTrack(.video)
    let a = try! p.append([Clip(source: wide, frameRate: .fps30)], track: p.tracks[0].id)[0]
    let b = try! p.append([Clip(source: tall, frameRate: .fps30)], track: v2)[0]
    return (p, a, b)
}

@Suite("Timelines", .timeLimit(.minutes(1)))
struct TimelineVersionTests {
    @Test("A project with one timeline is unchanged; a second one switches in and out")
    func switching() throws {
        var (p, a, _) = twoClips()
        #expect(p.timelines.count == 1)
        #expect(p.otherTimelines == nil)
        let first = p.activeTimelineID
        let copy = try p.addTimeline(name: "Cut B", from: first)
        #expect(p.activeTimelineName == "Cut B")
        #expect(p.timelines.map(\.name) == ["Timeline 1", "Cut B"])
        // The copy has its own ids and the same content.
        #expect(p.clip(a) == nil)
        #expect(p.tracks[0].clips.count == 1)
        #expect(p.tracks.allSatisfy { t in t.clips.allSatisfy { $0.id != a } })
        try p.split(at: Time(seconds: 4))
        #expect(p.tracks[0].clips.count == 2)
        try p.switchTimeline(to: first)
        #expect(p.tracks[0].clips.count == 1)
        #expect(p.clip(a) != nil)
        try p.switchTimeline(to: copy)
        #expect(p.tracks[0].clips.count == 2)
        #expect(p.timelines.map(\.name) == ["Timeline 1", "Cut B"])  // order is stable
        #expect(p.problems.isEmpty)
    }

    @Test("New timelines are empty with the same canvas; rename and delete keep the rest")
    func lifecycle() throws {
        var (p, _, _) = twoClips()
        p.settings.canvas = CanvasSize(width: 1080, height: 1920)
        let blank = try p.addTimeline()
        #expect(p.duration == .zero)
        #expect(p.settings.canvas.width == 1080)
        try p.renameTimeline(blank, to: "Vertical")
        #expect(throws: EditError.self) { try p.renameTimeline(blank, to: "timeline 1") }
        #expect(p.timeline(matching: "vertical") == blank)
        try p.deleteTimeline(blank)
        #expect(p.timelines.count == 1)
        #expect(p.otherTimelines == nil)
        #expect(p.duration > .zero)
        #expect(throws: EditError.self) { try p.deleteTimeline(p.activeTimelineID) }
    }

    @Test("Projects written before timelines open, and several timelines survive a round trip")
    func fileFormat() throws {
        var (p, _, _) = twoClips()
        let old = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(old == p)
        let text = String(decoding: try ProjectFile.encode(p), as: UTF8.self)
        #expect(!text.contains("otherTimelines") && !text.contains("multicams"))
        try p.addTimeline(name: "B", from: nil)
        let again = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(again == p)
        #expect(again.timelines.count == 2)
    }

    @Test("The ops list, create, duplicate, switch, rename and delete")
    func ops() async throws {
        var (p, _, _) = twoClips()
        let results = try await run(
            &p,
            [
                ["op": "timeline", "action": "duplicate", "name": "Tighter"], ["op": "timeline", "action": "rename", "name": "Tight"],
                ["op": "timeline", "action": "switch", "timeline": "Timeline 1"],
                ["op": "timeline", "action": "delete", "timeline": "Tight"],
            ])
        #expect((results[1]["name"] as? String) == "Tight")
        #expect(p.timelines.count == 1)
        await #expect(throws: FolioError.self) {
            var q = p; try await run(&q, [["op": "timeline", "action": "switch", "timeline": "nope"]])
        }
    }
}

@Suite("Layouts", .timeLimit(.minutes(1)))
struct LayoutTests {
    @Test("Split gives each clip half the frame, cropped to fit, and a 2:1 picture crops its sides")
    func split() async throws {
        var (p, a, b) = twoClips()
        try await run(&p, [["op": "apply_layout", "layout": "split", "clips": [a.description, b.description]]])
        let left = try #require(p.clip(a)).transform, right = try #require(p.clip(b)).transform
        #expect(abs(left.position.value.x + 0.25) < 1e-9 && abs(right.position.value.x - 0.25) < 1e-9)
        // 16:9 canvas, half-width slot: 0.889 aspect. The 2:1 picture keeps 44 % of its width.
        let crop = left.crop.value
        #expect(abs((1 - crop.left - crop.right) - 0.4444) < 0.001)
        #expect(crop.top == 0 && crop.bottom == 0)
        #expect(abs(left.scale.value - 1) < 1e-9)
        // The 4:3 picture is wider than 0.889 as well, so it crops its sides too.
        #expect(abs((1 - right.crop.value.left - right.crop.value.right) - 0.6667) < 0.001)
    }

    @Test("PiP puts the inset in its corner; anchors bias the crop; fit keeps the whole picture")
    func pip() async throws {
        var (p, a, b) = twoClips()
        let results = try await run(
            &p,
            [
                [
                    "op": "apply_layout", "layout": "pip", "corner": "top_left", "size": 0.25,
                    "slots": [["slot": "main", "clips": [a.description]], ["slot": "inset", "clip": b.description, "anchor_y": 0]],
                ]
            ])
        #expect(results[0]["warnings"] == nil)
        let inset = try #require(p.clip(b)).transform
        #expect(inset.position.value.x < -0.25 && inset.position.value.y < -0.25)
        #expect(abs(inset.scale.value - 0.25) < 1e-9)
        #expect(inset.crop.value.top == 0 && inset.crop.value.bottom > 0)
        try await run(&p, [["op": "apply_layout", "layout": "full", "fit": "fit", "clips": [a.description]]])
        let whole = try #require(p.clip(a)).transform
        #expect(whole.crop.value == .zero && whole.position.value == .zero)
        #expect(abs(whole.scale.value - 1) < 1e-9)
    }

    @Test("Sidebar and grid slots; too many clips and unknown slots are refused")
    func others() async throws {
        var (p, a, b) = twoClips()
        try await run(&p, [["op": "apply_layout", "layout": "sidebar", "sidebar": "left", "clips": [a.description, b.description]]])
        #expect(try #require(p.clip(b)).transform.position.value.x < 0)
        try await run(
            &p, [["op": "apply_layout", "layout": "grid", "rows": 2, "columns": 2, "slots": [["slot": "r2c2", "clips": [a.description]]]]])
        let t = try #require(p.clip(a)).transform
        #expect(abs(t.position.value.x - 0.25) < 1e-9 && abs(t.position.value.y - 0.25) < 1e-9)
        await #expect(throws: FolioError.self) {
            var q = p; try await run(&q, [["op": "apply_layout", "layout": "full", "clips": [a.description, b.description]]])
        }
        await #expect(throws: FolioError.self) {
            var q = p;
            try await run(&q, [["op": "apply_layout", "layout": "split", "slots": [["slot": "middle", "clips": [a.description]]]]])
        }
    }
}

@Suite("Markers and tracks", .timeLimit(.minutes(1)))
struct MarkerTrackTests {
    @Test("Range markers are created, changed, kept in order and removed")
    func markers() async throws {
        var (p, _, _) = twoClips()
        try await run(
            &p,
            [
                ["op": "marker", "at": 5, "name": "Fix audio", "duration": 2, "note": "pops", "color": "#FF0000"],
                ["op": "marker", "at": 1, "name": "Intro", "kind": "chapter"],
            ])
        #expect(p.markers.map(\.name) == ["Intro", "Fix audio"])
        let range = try #require(p.markers[1].range)
        #expect(range.start == Time(seconds: 5) && range.end == Time(seconds: 7))
        #expect(p.markers[1].color == "#FF0000" && p.markers[1].note == "pops")
        try await run(
            &p,
            [
                ["op": "update_marker", "marker": "Intro", "at": 8, "duration": 1],
                ["op": "update_marker", "marker": "Fix audio", "duration": 0],
            ])
        #expect(p.markers.map(\.name) == ["Fix audio", "Intro"])
        #expect(p.markers[0].duration == nil && p.markers[1].duration == Time(seconds: 1))
        try await run(&p, [["op": "remove_marker", "marker": 0]])
        #expect(p.markers.map(\.name) == ["Intro"])
        await #expect(throws: FolioError.self) {
            var q = p; try await run(&q, [["op": "remove_marker", "marker": "gone"]])
        }
    }

    @Test("Tracks reorder, rename, mute, hide, lock, sync-lock and remove; the primary stays put")
    func tracks() async throws {
        var (p, _, _) = twoClips()
        let v3 = p.addTrack(.video, name: "Overlay")
        #expect(p.tracks.map(\.name) == ["V1", "A1", "V2", "Overlay"])
        try await run(&p, [["op": "move_track", "track": "Overlay", "to": 1]])
        #expect(p.tracks.map(\.name) == ["V1", "Overlay", "A1", "V2"])
        await #expect(throws: FolioError.self) {
            var q = p; try await run(&q, [["op": "move_track", "track": "V1", "to": 2]])
        }
        await #expect(throws: FolioError.self) {
            var q = p; try await run(&q, [["op": "move_track", "track": "V2", "to": 0]])
        }
        try await run(
            &p, [["op": "track", "track": "Overlay", "name": "Logo", "hidden": true, "locked": true, "sync_locked": false, "muted": true]])
        let t = try #require(p.track(v3))
        #expect(t.name == "Logo" && t.isHidden && t.isLocked && t.isMuted && !t.isSyncLocked)
        try await run(&p, [["op": "track", "track": "Logo", "locked": false], ["op": "remove_track", "track": "Logo"]])
        #expect(p.tracks.map(\.name) == ["V1", "A1", "V2"])
    }

    @Test("Canvas: custom aspect, quality, HDR and the frame-rate guard")
    func canvas() async throws {
        var (p, _, _) = twoClips()
        try await run(&p, [["op": "canvas", "aspect": "2.39:1", "quality": "4K", "dynamic_range": "hdr_hlg"]])
        #expect(p.settings.canvas.height == 2160 && p.settings.canvas.width == 5162)
        #expect(p.settings.colorSpace == .rec2020HLG)
        try await run(&p, [["op": "canvas", "aspect": "9:16", "quality": "1080p", "dynamic_range": "sdr"]])
        #expect(p.settings.canvas == CanvasSize(width: 1080, height: 1920) && p.settings.colorSpace == .rec709)
        await #expect(throws: FolioError.self) {
            var q = p; try await run(&q, [["op": "canvas", "aspect": "16:9", "width": 1920]])
        }
        await #expect(throws: FolioError.self) {
            var q = p; try await run(&q, [["op": "canvas", "fps": 24]])
        }
        var empty = Project()
        try await run(&empty, [["op": "canvas", "fps": 24, "width": 3840, "height": 2160]])
        #expect(empty.settings.frameRate == .fps24)
    }
}

@Suite("Clip properties", .timeLimit(.minutes(1)))
struct ClipPropertyTests {
    @Test("Duration, opacity, blend mode and blur set; normal clears the blend; they survive saving")
    func properties() async throws {
        var (p, a, _) = twoClips()
        try await run(
            &p,
            [
                [
                    "op": "set_clip", "clip": a.description, "duration": 4, "opacity": 0.5, "blend_mode": "soft_light", "blur": 0.02,
                    "name": "Hero",
                ]
            ])
        var clip = try #require(p.clip(a))
        #expect(clip.duration == Time(seconds: 4) && clip.name == "Hero")
        #expect(clip.transform.opacity.value == 0.5 && clip.transform.blendMode == .softLight && clip.transform.blur?.value == 0.02)
        let again = try ProjectFile.decode(ProjectFile.encode(p))
        #expect(again.clip(a)?.transform.blendMode == .softLight && again.clip(a)?.transform.blurValue.value == 0.02)
        try await run(&p, [["op": "set_clip", "clip": a.description, "blend_mode": "normal", "blur": 0]])
        clip = try #require(p.clip(a))
        #expect(clip.transform.blendMode == nil && clip.transform.blur == nil)
        await #expect(throws: FolioError.self) {
            var q = p; try await run(&q, [["op": "set_clip", "clip": a.description, "blend_mode": "glow"]])
        }
        // Growing past the media's end is clamped like a trim.
        try await run(&p, [["op": "set_clip", "clip": a.description, "duration": 60]])
        #expect(try #require(p.clip(a)).duration == Time(seconds: 10))
    }

    @Test("Keyframes with easing replace the old ones and rebase when the clip is cut")
    func keyframes() async throws {
        var (p, a, _) = twoClips()
        try await run(
            &p,
            [
                [
                    "op": "set_keyframes", "clip": a.description, "property": "blur",
                    "keyframes": [[0, 0], [2, 0.05, "ease_out_cubic"], [4, 0]],
                ],
                [
                    "op": "set_keyframes", "clip": a.description, "property": "position",
                    "keyframes": [[0, -0.2, 0, "hold"], [1, 0.2, 0.1]],
                ],
                ["op": "set_keyframes", "clip": a.description, "property": "volume_db", "keyframes": [[0, 0], [1, -6]]],
            ])
        var clip = try #require(p.clip(a))
        let blur = try #require(clip.transform.blur)
        #expect(blur.keys.count == 3 && blur.keys[1].interpolation == .easeOutCubic)
        #expect(abs(blur.value(at: Time(seconds: 2)) - 0.05) < 1e-9)
        // Leaving the second keyframe, easeOutCubic falls faster than a line at the quarter point.
        #expect(blur.value(at: Time(seconds: 2.5)) < 0.05 * 0.75)
        #expect(clip.transform.position.value(at: Time(seconds: 0.5)).x == -0.2)  // hold
        #expect(abs(clip.audio.volume.value(at: Time(seconds: 1)) - AudioSettings.gain(decibels: -6)) < 1e-9)
        try await run(&p, [["op": "set_keyframes", "clip": a.description, "property": "blur", "keyframes": []]])
        clip = try #require(p.clip(a))
        #expect(clip.transform.blur == nil)
        await #expect(throws: FolioError.self) {
            var q = p;
            try await run(&q, [["op": "set_keyframes", "clip": a.description, "property": "blur", "keyframes": [[0, 0, "wobble"]]]])
        }
        for curve in Interpolation.allCases {
            #expect(curve.curve(0) == 0 || curve == .hold); #expect(curve == .hold || abs(curve.curve(1) - 1) < 1e-12)
        }
    }

    @Test("Copying settings takes transform (with blend and blur), effects and audio; sound and picture don't mix")
    func copySettings() async throws {
        var (p, a, b) = twoClips()
        try await run(
            &p,
            [
                ["op": "set_clip", "clip": a.description, "blend_mode": "multiply", "blur": 0.01, "opacity": 0.4],
                ["op": "effect", "clip": a.description, "type": "grain", "params": ["amount": 0.2]],
                ["op": "copy_clip_settings", "from": a.description, "clip": b.description, "attributes": ["transform", "effects"]],
            ])
        let copy = try #require(p.clip(b))
        #expect(copy.transform.blendMode == .multiply && copy.transform.opacity.value == 0.4 && copy.effects.count == 1)
        #expect(copy.effects[0].id != p.clip(a)?.effects[0].id)
        let sound = try await {
            var q = p
            try await run(&q, [["op": "detach_audio", "clip": a.description]])
            return q
        }()
        let audioClip = try #require(sound.tracks[1].clips.first)
        await #expect(throws: FolioError.self) {
            var q = sound; try await run(&q, [["op": "copy_clip_settings", "from": a.description, "clip": audioClip.id.description]])
        }
    }

    @Test("Swapping media keeps the edit, follows linked clips, and checks kind and length")
    func swap() async throws {
        var (p, a, _) = twoClips()
        try await run(&p, [["op": "detach_audio", "clip": a.description], ["op": "transform", "clip": a.description, "scale": 1.3]])
        var replacement = MediaSource(name: "new.mov", kind: .video, duration: Time(seconds: 12), frameRate: .fps30, hasAudio: true)
        replacement.width = 128
        replacement.height = 64
        p.sources.append(replacement)
        let results = try await run(&p, [["op": "swap_media", "clip": a.description, "source": replacement.id.description]])
        #expect((results[0]["clips"] as? [String])?.count == 2)  // the picture and its detached sound
        #expect(p.clip(a)?.sourceID == replacement.id && p.clip(a)?.transform.scale.value == 1.3)
        #expect(p.tracks[1].clips[0].sourceID == replacement.id)
        let short = MediaSource(name: "short.mov", kind: .video, duration: Time(seconds: 3), frameRate: .fps30, hasAudio: true)
        let audio = MediaSource(name: "music.m4a", kind: .audio, duration: Time(seconds: 30), hasAudio: true)
        p.sources += [short, audio]
        await #expect(throws: FolioError.self) {
            var q = p; try await run(&q, [["op": "swap_media", "clip": a.description, "source": short.id.description]])
        }
        await #expect(throws: FolioError.self) {
            var q = p; try await run(&q, [["op": "swap_media", "clip": a.description, "source": audio.id.description]])
        }
    }

    @Test("Link and unlink A/V")
    func links() async throws {
        var (p, a, b) = twoClips()
        try await run(&p, [["op": "link", "clips": [a.description, b.description]]])
        #expect(p.clip(a)?.groupID != nil && p.clip(a)?.groupID == p.clip(b)?.groupID)
        try await run(&p, [["op": "unlink", "clip": a.description]])
        #expect(p.clip(a)?.groupID == nil && p.clip(b)?.groupID == nil)
        await #expect(throws: FolioError.self) {
            var q = p; try await run(&q, [["op": "link", "clips": [a.description]]])
        }
    }
}

@Suite("Rendering blend and blur", .serialized, .timeLimit(.minutes(2)))
struct BlendRenderTests {
    private func pixel(_ png: Data) throws -> Double {
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try #require(
            CGContext(
                data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(
            image,
            in: CGRect(x: -Double(image.width) / 2, y: -Double(image.height) / 2, width: Double(image.width), height: Double(image.height)))
        return Double(bytes[0]) / 255
    }

    @Test("Multiply darkens what is below; normal covers it")
    func multiply() async throws {
        let folder = try TestMedia.folder()
        let grey = try await TestMedia.video(in: folder, seconds: 1, width: 128, height: 72, level: 200, name: "a.mov")
        let other = try await TestMedia.video(in: folder, seconds: 1, width: 128, height: 72, level: 160, name: "b.mov")
        let project = folder.appending(path: "blend.folio-video")
        _ = try await VideoAgent.create(project, sources: [grey, other], request: Data())
        let ops: [[String: Any]] = [
            ["op": "add_track", "kind": "video"], ["op": "append", "source": "b.mov", "track": "V2"],
        ]
        _ = try await VideoAgent.edit(project, ops: try json(ops), dryRun: false, check: allowAll)
        let normal = try await VideoAgent.preview(project, times: [0.3], maxDimension: 128)
        _ = try await VideoAgent.edit(
            project, ops: try json([["op": "set_clip", "clip": ["track": "V2", "index": 0], "blend_mode": "multiply"]]), dryRun: false,
            check: allowAll)
        let multiplied = try await VideoAgent.preview(project, times: [0.3], maxDimension: 128)
        let (n, m) = (try pixel(normal.png), try pixel(multiplied.png))
        #expect(abs(n - 160.0 / 255) < 0.12)
        #expect(m < n - 0.1)
        // Blur needs no neighbour: a blurred clip still draws.
        _ = try await VideoAgent.edit(
            project, ops: try json([["op": "set_clip", "clip": ["track": "V2", "index": 0], "blend_mode": "normal", "blur": 0.05]]),
            dryRun: false, check: allowAll)
        let blurred = try await VideoAgent.preview(project, times: [0.3], maxDimension: 128)
        #expect(abs(try pixel(blurred.png) - n) < 0.08)
    }
}

// MARK: - Multicam

/// Noise bursts on a quiet floor, so envelopes have structure to match.
private func burstSound(seconds: Double, rate: Double = 22_050, seed: UInt64 = 11) -> [Float] {
    var state = seed
    func next() -> Float {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(Int64(bitPattern: state >> 11) % 2000 - 1000) / 1000
    }
    var out = [Float](repeating: 0, count: Int(seconds * rate))
    var t = 0.1
    var level: Float = 0.02
    while t < seconds {
        level = [0.02, 0.5, 0.15, 0.7][Int(abs(next()) * 3.99)]
        let length = 0.15 + Double(abs(next())) * 0.5
        let range = Int(t * rate)..<min(out.count, Int((t + length) * rate))
        for i in range { out[i] = level * next() }
        t += length
    }
    return out
}

private func writeWav(_ samples: [Float], rate: Double = 22_050, to url: URL) throws {
    guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
        let data = buffer.floatChannelData?[0]
    else { throw CocoaError(.fileWriteUnknown) }
    samples.withUnsafeBufferPointer { data.update(from: $0.baseAddress!, count: samples.count) }
    buffer.frameLength = AVAudioFrameCount(samples.count)
    let file = try AVAudioFile(
        forWriting: url,
        settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
        ])
    try file.write(from: buffer)
}

@Suite("Multicam", .serialized, .timeLimit(.minutes(2)))
struct MulticamTests {
    @Test("Envelope matching finds a shift and says how sure it is")
    func correlation() {
        var state: UInt64 = 5
        let reference: [Float] = (0..<6000).map { i in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Int64(bitPattern: state >> 11) % 1000) / 500 - 1 + (i % 400 < 40 ? 2 : 0)
        }
        let other = AudioSync.centred(Array(reference[1234..<5000]))
        let match = AudioSync.match(other, to: AudioSync.centred(reference), maxLag: 60)
        #expect(match?.offset == 12.34)
        #expect((match?.confidence ?? 0) > 0.3)
        // Unrelated noise has no confident match.
        var s2: UInt64 = 99
        let noise: [Float] = (0..<3000).map { _ in
            s2 = s2 &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Int64(bitPattern: s2 >> 11) % 1000) / 500 - 1
        }
        let unrelated = AudioSync.match(AudioSync.centred(noise), to: AudioSync.centred(Array(reference[..<3000])), maxLag: 20)
        #expect((unrelated?.confidence ?? 0) < 0.3)
        #expect(AudioSync.match([1, 2], to: reference) == nil)
    }

    @Test("Two microphones line up by sound; cameras are pinned; the angles switch and dissolve")
    func groupLifecycle() async throws {
        let folder = try TestMedia.folder()
        let sound = burstSound(seconds: 12)
        let rate = 22_050.0
        let micA = folder.appending(path: "micA.wav"), micB = folder.appending(path: "micB.wav")
        try writeWav(sound, to: micA)
        // B started recording 1.5 s after A, so its time zero is 1.5 s into A's clock.
        try writeWav(Array(sound[Int(1.5 * rate)...]), to: micB)
        let camA = try await TestMedia.video(in: folder, seconds: 4, width: 128, height: 72, level: 60, name: "camA.mov")
        let camB = try await TestMedia.video(in: folder, seconds: 4, width: 128, height: 72, level: 200, name: "camB.mov")
        let project = folder.appending(path: "show.folio-video")
        _ = try await VideoAgent.create(project, sources: [micA, micB, camA, camB], request: try json(["place_first": false]))

        let created = try object(
            try await VideoAgent.edit(
                project,
                ops: try json([
                    [
                        "op": "create_multicam", "name": "Show", "master": "micA",
                        "members": [
                            ["source": "micA.wav", "kind": "mic"], ["source": "micB.wav", "kind": "mic"],
                            ["source": "camA.mov", "kind": "angle", "label": "wide", "offset_s": 0],
                            ["source": "camB.mov", "kind": "angle", "label": "close", "offset_s": 2],
                        ],
                    ]
                ]), dryRun: false, check: allowAll))
        let result = try #require((created["results"] as? [[String: Any]])?.first)
        let members = try #require(result["members"] as? [[String: Any]])
        let b = try #require(members.first { ($0["label"] as? String) == "micB" })
        #expect(abs((b["offset_s"] as? Double ?? 0) - 1.5) < 0.03)
        #expect(b["method"] as? String == "audio" && (b["confidence"] as? Double ?? 0) > 0.4)
        #expect(try #require(members.first { ($0["label"] as? String) == "close" })["method"] as? String == "pinned")
        #expect(created["action_id"] as? String != nil)

        var p = try VideoAgent.load(project)
        let group = try #require(p.multicams?.first)
        #expect(p.tracks.map(\.name).contains("Show program") && p.tracks.map(\.name).contains("micB"))
        #expect(p.multicamProgram(group.id).map(\.angle) == ["wide"])
        // "close" recorded from 2.0 s: asking for 1.0-3.0 s is applied from 2.0 and the first second skipped.
        let switched = try await run2(
            &p, [["op": "change_cam", "entries": [["range": [1, 3], "angle": "close"], ["range": [3, 3.5], "angle": "wide"]]]])
        #expect(switched["switched"] as? Int == 2)
        #expect((switched["skipped"] as? [[String: Any]])?.count == 1)
        #expect(p.multicamProgram(group.id).map(\.angle) == ["wide", "close", "wide"])
        let close = try #require(p.tracks.first { $0.name == "Show program" }?.clips.first { $0.multicam?.angle == "close" })
        #expect(close.start == Time(seconds: 2) && close.sourceStart == .zero && close.end == Time(seconds: 3))
        // Mics are not cameras.
        await #expect(throws: FolioError.self) {
            var q = p; _ = try await run2(&q, [["op": "change_cam", "entries": [["range": [1, 2], "angle": "micA"]]]])
        }

        let info = try await run2(&p, [["op": "get_multicam"]])
        #expect((info["program"] as? [[Any]])?.count == 3)
        _ = try await run2(&p, [["op": "dissolve_multicam"]])
        #expect(p.multicams == nil && p.tracks.flatMap(\.clips).allSatisfy { $0.multicam == nil })
        #expect(p.tracks.flatMap(\.clips).count == 6)
        #expect(try ProjectFile.decode(ProjectFile.encode(p)) == p)
    }

    @Test("A recording that can't be matched is refused with advice, not guessed")
    func weakMatch() async throws {
        let folder = try TestMedia.folder()
        try writeWav(burstSound(seconds: 8, seed: 3), to: folder.appending(path: "a.wav"))
        try writeWav(burstSound(seconds: 8, seed: 9_001), to: folder.appending(path: "b.wav"))
        let project = folder.appending(path: "x.folio-video")
        _ = try await VideoAgent.create(
            project, sources: [folder.appending(path: "a.wav"), folder.appending(path: "b.wav")], request: try json(["place_first": false]))
        let cam = try await TestMedia.video(in: folder, seconds: 2, width: 64, height: 36, name: "c.mov")
        await #expect(throws: FolioError.self) {
            _ = try await VideoAgent.edit(
                project,
                ops: try json([
                    [
                        "op": "create_multicam",
                        "members": [
                            ["source": cam.path, "kind": "angle", "offset_s": 0], ["source": "a.wav", "kind": "mic"],
                            ["source": "b.wav", "kind": "mic"],
                        ],
                    ]
                ]),
                dryRun: false, check: allowAll)
        }
    }

    nonisolated private func run2(_ p: inout Project, _ ops: [[String: Any]]) async throws -> [String: Any] {
        let results = try await VideoOps.apply(ops, to: &p, context: VideoOps.Context(check: allowAll, progress: nil))
        #expect(p.problems.isEmpty)
        return results[0]
    }
}

@Suite("Scenes", .serialized, .timeLimit(.minutes(2)))
struct SceneSplitTests {
    @Test("detect_scenes splits a clip where the picture cuts, with its linked sound")
    func scenes() async throws {
        let folder = try TestMedia.folder()
        let url = folder.appending(path: "cut.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoEncoderSpecificationKey: TestMedia.softwareEncoder, AVVideoWidthKey: 64,
                AVVideoHeightKey: 64,
                AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 1, AVVideoAverageBitRateKey: 4_000_000],
            ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 64,
                kCVPixelBufferHeightKey as String: 64,
            ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for i in 0..<60 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<64 {
                for x in 0..<64 {
                    let o = y * row + x * 4
                    (base[o], base[o + 1], base[o + 2], base[o + 3]) = i < 30 ? (0, 0, 220, 255) : (220, 40, 0, 255)
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        let project = folder.appending(path: "cut.folio-video")
        _ = try await VideoAgent.create(project, sources: [url], request: Data())
        let out = try object(try await VideoAgent.edit(project, ops: try json([["op": "detect_scenes"]]), dryRun: false, check: allowAll))
        #expect(((out["results"] as? [[String: Any]])?.first?["splits"] as? Int) == 1)
        let p = try VideoAgent.load(project)
        #expect(p.tracks[0].clips.count == 2 && p.tracks[0].clips[1].start == Time(seconds: 1))
        #expect(p.problems.isEmpty)
    }

    @Test("Sampling a range gives evenly spaced times, ends included")
    func even() {
        #expect(VideoAgent.evenTimes(from: 2, to: 10, count: 5) == [2, 4, 6, 8, 10])
        #expect(VideoAgent.evenTimes(from: 2, to: 10, count: 1) == [2])
        #expect(VideoAgent.evenTimes(from: 0, to: 1, count: 50).count == 12)
    }
}

// MARK: - History

@Suite("History", .serialized, .timeLimit(.minutes(2)))
struct HistoryTests {
    private func edit(_ project: URL, _ ops: [[String: Any]]) async throws -> [String: Any] {
        try object(try await VideoAgent.edit(project, ops: try json(ops), dryRun: false, check: allowAll))
    }

    private func history(_ project: URL, _ request: [String: Any]) async throws -> [String: Any] {
        try object(try await VideoAgent.history(project, request: try json(request)))
    }

    @Test("Edits get ids; undoing one reverts it and what came after; the undo can be undone")
    func undo() async throws {
        let folder = try TestMedia.folder()
        let video = try await TestMedia.video(in: folder, seconds: 3, width: 64, height: 36, level: 100)
        let project = folder.appending(path: "h.folio-video")
        _ = try await VideoAgent.create(project, sources: [video], request: Data())
        let a1 = try #require(try await edit(project, [["op": "split", "at": 1]])["action_id"] as? String)
        let a2 = try #require(
            try await edit(project, [["op": "split", "at": 2], ["op": "marker", "at": 1, "name": "x"]])["action_id"] as? String)
        let a3 = try #require(
            try await edit(project, [["op": "effect", "clip": ["track": "V1", "index": 0], "type": "grain"]])["action_id"] as? String)
        #expect([a1, a2, a3] == ["a1", "a2", "a3"])
        #expect(ProjectHistory(project: project).folder.lastPathComponent == "h.folio-video-history")
        // A dry run and a no-op leave no record.
        let dry = try object(
            try await VideoAgent.edit(project, ops: try json([["op": "split", "at": 0.5]]), dryRun: true, check: allowAll))
        #expect(dry["action_id"] == nil)

        let listed = try await history(project, [:])
        #expect((listed["actions"] as? [[String: Any]])?.map { $0["id"] as? String } == ["a3", "a2", "a1"])
        let undone = try await history(project, ["action": "undo", "id": "a2"])
        #expect(undone["reverted"] as? [String] == ["a2", "a3"])
        var p = try VideoAgent.load(project)
        #expect(p.tracks[0].clips.count == 2 && p.markers.isEmpty && p.tracks[0].clips[0].effects.isEmpty)
        // Taking the undo back restores everything.
        let redo = try #require(undone["action_id"] as? String)
        _ = try await history(project, ["action": "undo", "id": redo])
        p = try VideoAgent.load(project)
        #expect(p.tracks[0].clips.count == 3 && p.markers.count == 1 && p.tracks[0].clips[0].effects.count == 1)
        await #expect(throws: FolioError.self) { _ = try await history(project, ["action": "undo", "id": "a99"]) }
    }

    @Test("Named snapshots save, replace, restore (undoably) and delete")
    func snapshots() async throws {
        let folder = try TestMedia.folder()
        let video = try await TestMedia.video(in: folder, seconds: 3, width: 64, height: 36, level: 100)
        let project = folder.appending(path: "s.folio-video")
        _ = try await VideoAgent.create(project, sources: [video], request: Data())
        _ = try await history(project, ["action": "save", "name": "Rough cut", "note": "before music"])
        _ = try await edit(project, [["op": "split", "at": 1], ["op": "split", "at": 2]])
        let restored = try await history(project, ["action": "restore", "name": "rough cut"])
        #expect(try VideoAgent.load(project).tracks[0].clips.count == 1)
        let again = try await history(project, ["action": "undo", "id": try #require(restored["action_id"] as? String)])
        #expect(try VideoAgent.load(project).tracks[0].clips.count == 3)
        #expect((again["snapshots"] as? [[String: Any]])?.first?["note"] as? String == "before music")
        _ = try await history(project, ["action": "save", "name": "ROUGH CUT"])
        #expect(try ProjectHistory(project: project).load().snapshots.count == 1)
        _ = try await history(project, ["action": "delete", "name": "Rough cut"])
        #expect(try ProjectHistory(project: project).load().snapshots.isEmpty)
        await #expect(throws: FolioError.self) { _ = try await history(project, ["action": "restore", "name": "Rough cut"]) }
        // Nothing was written outside the history folder and the project.
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
        #expect(names == ["s.folio-video", "s.folio-video-history", "video.mov"])
    }

    @Test("The log keeps only the most recent actions")
    func limit() throws {
        let folder = try TestMedia.folder()
        let history = ProjectHistory(project: folder.appending(path: "l.folio-video"))
        for i in 0..<(ProjectHistory.limit + 5) { try history.record(before: Data("\(i)".utf8), summary: "op \(i)") }
        let index = history.load()
        #expect(index.actions.count == ProjectHistory.limit)
        #expect(index.actions.first?.summary == "op 5")
        #expect(throws: FolioError.self) { try history.action("a1") }
        let files = try FileManager.default.contentsOfDirectory(
            atPath: history.folder.appending(path: "actions").path(percentEncoded: false))
        #expect(files.count == ProjectHistory.limit)
    }
}

@Suite("History is untrusted input", .serialized, .timeLimit(.minutes(1)))
struct HistorySafetyTests {
    @Test("A crafted index can't read or delete files outside the history folder")
    func traversal() throws {
        let folder = try TestMedia.folder()
        let victim = folder.appending(path: "victim.txt")
        try Data("keep".utf8).write(to: victim)
        let history = ProjectHistory(project: folder.appending(path: "t.folio-video"))
        try history.record(before: Data("one".utf8), summary: "one")
        // Paths in the index are ignored: ids and uids decide where files are.
        let crafted = """
            {"next": 9, "actions": [{"id": "../../victim.txt", "time": 0, "summary": "x", "file": "../victim.txt"},
                                    {"id": "a1", "time": 0, "summary": "ok", "file": "../victim.txt"}],
             "snapshots": [{"name": "s", "time": 0, "uid": "../victim.txt", "file": "../victim.txt"}]}
            """
        try Data(crafted.utf8).write(to: history.folder.appending(path: "index.json"))
        let index = history.load()
        #expect(index.actions.map(\.id) == ["a1"] && index.snapshots.isEmpty)
        #expect(index.actions[0].file == "actions/a1.folio-video")
        #expect(throws: FolioError.self) { try history.snapshot("s") }
        try history.dropActions(from: "a1")
        #expect(FileManager.default.fileExists(atPath: victim.path(percentEncoded: false)))
        // A symlinked actions folder can't be used to reach outside either.
        let outside = try TestMedia.folder()
        try Data("secret".utf8).write(to: outside.appending(path: "a1.folio-video"))
        try? FileManager.default.removeItem(at: history.folder.appending(path: "actions"))
        try FileManager.default.createSymbolicLink(at: history.folder.appending(path: "actions"), withDestinationURL: outside)
        try Data("{\"next\":2,\"actions\":[{\"id\":\"a1\",\"time\":0,\"summary\":\"x\"}],\"snapshots\":[]}".utf8)
            .write(to: history.folder.appending(path: "index.json"))
        #expect(throws: FolioError.self) { _ = try history.read("actions/a1.folio-video") }
        try history.dropActions(from: "a1")
        #expect(FileManager.default.fileExists(atPath: outside.appending(path: "a1.folio-video").path(percentEncoded: false)))
    }

    @Test("A history folder that is a link is refused")
    func linkedFolder() throws {
        let folder = try TestMedia.folder(), elsewhere = try TestMedia.folder()
        let history = ProjectHistory(project: folder.appending(path: "l.folio-video"))
        try FileManager.default.createSymbolicLink(at: history.folder, withDestinationURL: elsewhere)
        #expect(throws: FolioError.self) { try history.record(before: Data(), summary: "x") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path(percentEncoded: false)).isEmpty)
    }
}
