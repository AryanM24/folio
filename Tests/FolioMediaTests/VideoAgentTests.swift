import AVFoundation
import AppKit
import FolioKit
import ImageIO
import Testing

@testable import FolioMedia

// The agent-facing editor: colour math, ops on a project file, and the render path, on small
// generated media.

private let allowAll: VideoAgent.PathCheck = { path, _ in URL(filePath: path) }

private func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

private func object(_ data: Data) throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]) }

/// A project in a fresh folder: a 2 s grey (or ramp) clip on V1, 320×180 at 30 fps.
private func makeProject(level: UInt8? = nil, seconds: Double = 2) async throws -> (folder: URL, project: URL, video: URL) {
    let folder = try TestMedia.folder()
    let video = try await TestMedia.video(in: folder, seconds: seconds, width: 320, height: 180, level: level)
    let project = folder.appending(path: "cut.folio-video")
    _ = try await VideoAgent.create(project, sources: [video], request: Data())
    return (folder, project, video)
}

@discardableResult
private func edit(_ project: URL, _ ops: [[String: Any]]) async throws -> [String: Any] {
    try object(try await VideoAgent.edit(project, ops: try json(ops), dryRun: false, check: allowAll))
}

/// The sRGB colour at the centre (or `y`, 0 top … 1 bottom) of a preview PNG, 0…1.
private func pixel(_ png: Data, y: Double = 0.5) throws -> [Double] {
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = try #require(
        CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let w = Double(image.width), h = Double(image.height)
    context.draw(image, in: CGRect(x: -w / 2, y: -h * (1 - y), width: w, height: h))
    return bytes.prefix(3).map { Double($0) / 255 }
}

@Suite("Colour math")
struct ColourMathTests {
    @Test("Apple Log decodes what it encodes, and 18 % grey sits where Apple puts it")
    func appleLogRoundTrip() {
        for x in [0.0, 0.005, 0.01, 0.18, 1, 8, 40] {
            #expect(abs(LogColor.AppleLog.decode(LogColor.AppleLog.encode(x)) - x) < 1e-6 * max(1, x))
        }
        #expect(abs(LogColor.AppleLog.encode(0.18) - 0.488) < 0.002)
        // The two pieces meet.
        let pt = LogColor.AppleLog.pt
        #expect(abs(LogColor.AppleLog.decode(pt - 1e-9) - LogColor.AppleLog.decode(pt + 1e-9)) < 1e-6)
    }

    @Test("The SDR roll-off is monotone, keeps black, and never passes white")
    func filmic() {
        var last = -1.0
        for i in 0...200 {
            let v = LogColor.filmic(Double(i) / 10)
            #expect(v >= last && v <= 1)
            last = v
        }
        #expect(LogColor.filmic(0) == 0)
        let grey = LogColor.output(fromCode: [0.488, 0.488, 0.488], hdr: false)
        #expect(grey.allSatisfy { abs($0 - 0.2) < 0.03 })  // linear, ≈ 0.44 in Rec.709 code values
    }

    @Test("A neutral grade changes nothing; lift raises black; gain lowers white")
    func gradeBasics() {
        let neutral = Grade()
        for c in [[0.0, 0.0, 0.0], [0.2, 0.5, 0.8], [1.0, 1.0, 1.0]] {
            #expect(zip(GradeCube.evaluate(neutral, c), c).allSatisfy { abs($0 - $1) < 1e-9 })
        }
        var g = Grade()
        g.lift = ColorTriple(0.1)
        g.gain = ColorTriple(0.9)
        #expect(abs(GradeCube.evaluate(g, [0, 0, 0])[0] - 0.09) < 1e-9)
        #expect(abs(GradeCube.evaluate(g, [1, 1, 1])[0] - 0.9) < 1e-9)
    }

    @Test("Curves pass through their points without overshooting")
    func curves() {
        let curve = GradeCube.Curve([CurvePoint(x: 0.25, y: 0.15), CurvePoint(x: 0.75, y: 0.85)])
        #expect(abs(curve.value(0.25) - 0.15) < 1e-9)
        #expect(abs(curve.value(0.75) - 0.85) < 1e-9)
        var last = -1.0
        for i in 0...100 {
            let v = curve.value(Double(i) / 100)
            #expect(v >= last - 1e-12 && v >= -1e-9 && v <= 1 + 1e-9)
            last = v
        }
    }

    @Test("A blue secondary moves blues and leaves greys and reds alone")
    func secondary() {
        var g = Grade()
        g.secondaries = [HueAdjustment(hue: 240, width: 60, hueShift: 0, saturation: 0, luminance: 0)]
        let blue = GradeCube.evaluate(g, [0.1, 0.1, 0.8])
        #expect(abs(blue[0] - blue[2]) < 0.05)  // desaturated
        #expect(GradeCube.evaluate(g, [0.5, 0.5, 0.5]) == [0.5, 0.5, 0.5])
        let red = GradeCube.evaluate(g, [0.8, 0.1, 0.1])
        #expect(abs(red[0] - 0.8) < 1e-9 && abs(red[2] - 0.1) < 1e-9)
    }

    @Test("EQ: a flat peak passes the signal; a high-pass removes DC")
    func eq() {
        var flat = AudioEQ.Filter(EQBand(kind: .peak, frequency: 1000, gain: 0), sampleRate: 48_000)
        for i in 0..<100 {
            let x = sin(Double(i) / 5)
            #expect(abs(flat.process(x) - x) < 1e-9)
        }
        var hp = AudioEQ.Filter(EQBand(kind: .highPass, frequency: 100), sampleRate: 48_000)
        var y = 1.0
        for _ in 0..<48_000 { y = hp.process(1) }
        #expect(abs(y) < 1e-3)
    }
}

@Suite("Video agent ops", .serialized)
struct VideoAgentOpsTests {
    @Test("Create places the clip on V1 at the source's size and rate")
    func create() async throws {
        let (_, project, _) = try await makeProject()
        let d = try object(try VideoAgent.describe(project))
        let settings = try #require(d["settings"] as? [String: Any])
        #expect(settings["width"] as? Int == 320)
        #expect(settings["fps"] as? Double == 30)
        #expect(d["duration_s"] as? Double == 2)
        let tracks = try #require(d["tracks"] as? [[String: Any]])
        #expect(tracks.first?["clip_count"] as? Int == 1)
        // Never replaces a file.
        await #expect(throws: (any Error).self) { _ = try await VideoAgent.create(project, sources: [], request: Data()) }
    }

    @Test("Cuts, trims, ripple deletes, reordering and speed keep the project healthy")
    func timelineEdits() async throws {
        let (_, project, _) = try await makeProject()
        let r = try await edit(
            project,
            [
                ["op": "split", "at": 0.5], ["op": "split", "at": 1.0], ["op": "split", "at": 1.5],
                ["op": "delete", "clip": ["track": "V1", "index": 1]],  // ripple: 2.0 → 1.5
                ["op": "move", "clip": ["track": "V1", "index": 2], "to": 0],  // the last piece first
                ["op": "trim", "clip": ["track": "V1", "index": 0], "edge": "end", "to": 0.4, "ripple": true],
                ["op": "speed", "clip": ["track": "V1", "index": 1], "speed": 2],
                ["op": "transition", "clip": ["track": "V1", "index": 2], "kind": "dissolve", "duration": 0.2],
            ])
        #expect((r["problems"] as? [String])?.isEmpty == true)
        let p = try VideoAgent.load(project)
        let clips = p.tracks[0].clips
        #expect(clips.count == 3)
        #expect(clips[0].sourceStart == Time(seconds: 1.5))  // the reordered piece leads
        #expect(clips[0].duration == Time(value: 12, timescale: 30))  // trimmed to 0.4 s
        #expect(clips[1].retime.constantSpeed == Rational(2))
        #expect(clips[2].transitionIn?.kind == .dissolve)
        #expect(p.problems.isEmpty)
    }

    @Test("A failing op saves nothing and names itself")
    func atomic() async throws {
        let (_, project, _) = try await makeProject()
        let before = try Data(contentsOf: project)
        await #expect {
            _ = try await edit(project, [["op": "split", "at": 1.0], ["op": "trim", "clip": "not-a-clip", "to": 1]])
        } throws: { error in
            (error as? FolioError)?.message.hasPrefix("op 1 (trim)") == true
        }
        #expect(try Data(contentsOf: project) == before)
        await #expect(throws: (any Error).self) { _ = try await edit(project, [["op": "split", "at": 1, "typo": true]]) }
        await #expect(throws: (any Error).self) { _ = try await edit(project, [["op": "explode"]]) }
    }

    @Test("Effects upsert one per type; the master stack, log input, titles, audio and tracks")
    func lookAndSound() async throws {
        let (folder, project, _) = try await makeProject()
        let tone = try TestMedia.tone(in: folder, seconds: 2)
        try await edit(
            project,
            [
                ["op": "effect", "clips": "all", "type": "grade", "params": ["lift": [0, 0.01, 0.02], "saturation": 1.2]],
                ["op": "effect", "clips": "all", "type": "grade", "params": ["gain": 1.1]],
                ["op": "effect", "clips": "all", "type": "vignette", "params": ["intensity": 0.5]],
                ["op": "effect", "target": "master", "type": "letterbox", "params": ["aspect": 2.39]],
                ["op": "effect", "target": "master", "type": "grain", "params": ["amount": 0.1]],
                ["op": "remove_effect", "target": "master", "type": "grain"],
                ["op": "log_input", "source": "video.mov", "conversion": "tone_mapped", "exposure": 0.5],
                ["op": "punch_in", "clip": ["track": "V1", "index": 0], "scale": 1.2, "at": 0.5, "duration": 1],
                ["op": "title", "text": "Hello", "at": 0.5, "duration": 1, "animation_in": "fade"],
                ["op": "add_track", "kind": "audio", "name": "Music"],
                ["op": "insert", "source": tone.path, "track": "Music", "at": 0, "mode": "overwrite"],
                ["op": "track", "track": "Music", "volume_db": -12, "ducking": ["amount_db": -9]],
                ["op": "audio", "track": "Music", "fade_in": 0.5, "eq": [["kind": "low_shelf", "frequency": 120, "gain_db": -3]]],
                ["op": "marker", "at": 1, "name": "Act 2", "kind": "chapter"],
            ])
        let p = try VideoAgent.load(project)
        let clip = p.tracks[0].clips[0]
        let grades = clip.effects.compactMap { if case .grade(let g) = $0.kind { g } else { nil } }
        #expect(grades.count == 1 && grades[0].gain == ColorTriple(1.1) && grades[0].lift == ColorTriple(0))
        #expect(clip.effects.count == 2)
        #expect(p.settings.masterEffects?.count == 1)
        #expect(p.sources[0].log == LogInput(conversion: .toneMapped, exposure: 0.5))
        #expect(clip.transform.scale.value(at: Time(seconds: 1.5)) == 1.2)
        #expect(clip.transform.scale.value(at: .zero) == 1)
        let titles = try #require(p.tracks.first { $0.kind == .title })
        #expect(titles.clips.count == 1)
        let music = try #require(p.tracks.first { $0.name == "Music" })
        #expect(abs(music.volume - AudioSettings.gain(decibels: -12)) < 1e-9)
        #expect(music.ducking?.amount == -9)
        #expect(music.clips[0].audio.eq == [EQBand(kind: .lowShelf, frequency: 120, gain: -3)])
        #expect(p.chapters.count == 1)
        #expect(p.problems.isEmpty)
    }

    @Test("A music bed on a ducked track isn't treated as speech")
    func musicIsNotSpeech() async throws {
        let (folder, project, _) = try await makeProject()
        let tone = try TestMedia.tone(in: folder, seconds: 2)
        _ = try await edit(
            project,
            [
                ["op": "add_track", "kind": "audio", "name": "Music"],
                ["op": "insert", "source": tone.path, "track": "Music", "at": 0, "mode": "overwrite"],
            ])
        #expect(VideoOps.spokenSources(try VideoAgent.load(project)).map(\.name) == ["tone.wav"])
        _ = try await edit(
            project,
            [["op": "split", "at": 1, "track": "V1"], ["op": "delete", "clip": ["track": "V1", "index": 1], "ripple": false]])
        _ = try await edit(project, [["op": "trim", "clip": ["track": "Music", "index": 0], "edge": "end", "to": "V1"]])
        #expect(try VideoAgent.load(project).duration == Time(seconds: 1))  // the bed now ends with the picture
        _ = try await edit(project, [["op": "track", "track": "Music", "ducking": true]])
        #expect(VideoOps.spokenSources(try VideoAgent.load(project)).isEmpty)  // the test clip has no sound
    }

    @Test("Loudness normalisation meters the whole mix and sets the master gain")
    func loudness() async throws {
        let (folder, project, _) = try await makeProject()
        let tone = try TestMedia.tone(in: folder, seconds: 2, amplitude: 0.05)
        try await edit(
            project,
            [
                ["op": "add_track", "kind": "audio", "name": "Tone"],
                ["op": "insert", "source": tone.path, "track": "Tone", "at": 0, "mode": "overwrite"],
            ])
        let r = try await edit(project, [["op": "normalize_loudness", "target_lufs": -16]])
        let result = try #require((r["results"] as? [[String: Any]])?.first)
        let gain = try #require(result["gain_db"] as? Double)
        #expect(gain > 5)  // a −29 dBFS sine needs lifting
        let p = try VideoAgent.load(project)
        var options = RenderOptions()
        options.analysis = CachedAnalysis()
        let after = try await VideoRender.measureMix(try await TimelineBuilder.build(p, options: options)) { _ in }
        #expect(abs(after.integrated - -16) < 0.5)
    }
}

@Suite("Video agent render", .serialized)
struct VideoAgentRenderTests {
    @Test("Renders an MP4 with the edit's length, and refuses to replace it")
    func render() async throws {
        let (folder, project, _) = try await makeProject()
        try await edit(project, [["op": "split", "at": 1], ["op": "delete", "clip": ["track": "V1", "index": 0]]])
        let out = folder.appending(path: "out.mp4")
        let info = try object(try await VideoAgent.render(project, to: out, request: try json(["codec": "h264", "quality": "draft"])))
        #expect(abs((info["duration_s"] as? Double ?? 0) - 1) < 0.05)
        #expect((info["video"] as? [String: Any])?["codec"] as? String == "h264")
        await #expect(throws: (any Error).self) { _ = try await VideoAgent.render(project, to: out, request: Data()) }
    }

    @Test("HDR renders 10-bit HEVC tagged HLG")
    func hdr() async throws {
        let (folder, project, _) = try await makeProject(seconds: 1)
        let out = folder.appending(path: "hdr.mp4")
        let info = try object(
            try await VideoAgent.render(
                project, to: out, request: try json(["dynamic_range": "hdr_hlg", "quality": 0.5, "range": [0, 0.5]])))
        let video = try #require(info["video"] as? [String: Any])
        #expect(video["codec"] as? String == "hevc")
        #expect((video["color"] as? [String: Any])?["hdr"] as? Bool == true)
    }

    @Test("A cancelled render leaves no file")
    func cancel() async throws {
        let (folder, project, _) = try await makeProject(seconds: 4)
        let out = folder.appending(path: "cancelled.mp4")
        let task = Task { try await VideoAgent.render(project, to: out, request: Data()) }
        task.cancel()
        await #expect(throws: (any Error).self) { _ = try await task.value }
        #expect(!FileManager.default.fileExists(atPath: out.path(percentEncoded: false)))
    }

    @Test("Apple Log code values come out as graded Rec.709, and the flat option keeps them")
    func appleLog() async throws {
        // 125/255 ≈ Apple Log's 18 % grey.
        let (_, project, _) = try await makeProject(level: 125)
        try await edit(project, [["op": "log_input", "source": "video.mov", "conversion": "none"]])
        let flat = try pixel(try await VideoAgent.preview(project, times: [0.5], maxDimension: 160).png)
        try await edit(project, [["op": "log_input", "source": "video.mov", "conversion": "tone_mapped"]])
        let converted = try pixel(try await VideoAgent.preview(project, times: [0.5], maxDimension: 160).png)
        #expect(abs(flat[1] - 0.49) < 0.06)  // unconverted: the code value itself
        #expect(abs(converted[1] - 0.49) < 0.08)  // mid grey stays mid grey after the roll-off
        try await edit(project, [["op": "log_input", "source": "video.mov", "exposure": 2]])
        let brighter = try pixel(try await VideoAgent.preview(project, times: [0.5], maxDimension: 160).png)
        #expect(brighter[1] > converted[1] + 0.1)
    }

    @Test("Preview draws the master letterbox and a contact sheet of several times")
    func preview() async throws {
        let (_, project, _) = try await makeProject(level: 200)
        try await edit(project, [["op": "effect", "target": "master", "type": "letterbox", "params": ["aspect": 2.39]]])
        let (png, info) = try await VideoAgent.preview(project, times: [0.5], maxDimension: 320)
        #expect(try pixel(png, y: 0.02)[1] < 0.05)  // bar
        #expect(try pixel(png, y: 0.5)[1] > 0.6)  // picture
        let sheet = try object(try await VideoAgent.preview(project, times: [0.1, 0.5, 1, 1.5], maxDimension: 320).info)
        #expect(sheet["columns"] as? Int == 2)
        #expect(try object(info)["width"] as? Int == 320)
    }
}
