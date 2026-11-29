import AVFoundation  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import Testing

@testable import FolioConvert

@Suite("Subtitles", .timeLimit(.minutes(1)))
struct SubtitleConverterTests {
    static let srt = "1\n00:00:00,500 --> 00:00:01,250\nHello, world.\n\n2\n00:00:01,500 --> 00:00:02,000\nTwo\nlines & <b>\n"

    @Test("Targets: srt, vtt and ass become each other; only ass loses anything")
    func targets() {
        #expect(Set(SubtitleConverter.targets(from: .srt).map(\.to)) == [.vtt, .ass])
        #expect(SubtitleConverter.targets(from: .vtt).allSatisfy { $0.losslessAvailable })
        #expect(SubtitleConverter.targets(from: .ass).allSatisfy { !$0.losslessAvailable && $0.drops.contains("styles") })
        #expect(Set(VideoConverter.targets(from: .mp4).map(\.to)).isSuperset(of: [.srt, .vtt]))
    }

    @Test("srt → vtt → srt is identical, and verified")
    func roundTrip() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let srt = dir.appending(path: "a.srt")
        try Self.srt.write(to: srt, atomically: true, encoding: .utf8)
        let vtt = await Engine.run(ConvertRequest(inputs: [srt], target: .vtt)).results[0]
        #expect(vtt.status == .ok, "\(String(describing: vtt.error))")
        #expect(vtt.verification?.passed == true)
        let vttText = try String(contentsOf: URL(fileURLWithPath: try #require(vtt.output)), encoding: .utf8)
        #expect(vttText.hasPrefix("WEBVTT\n\n00:00:00.500 --> 00:00:01.250\n"))
        #expect(vttText.contains("lines &amp; &lt;b&gt;"))

        let back = await Engine.run(
            ConvertRequest(inputs: [URL(fileURLWithPath: vtt.output!)], target: .srt, outputDirectory: dir.appending(path: "out"))
        ).results[0]
        #expect(back.status == .ok)
        #expect(try String(contentsOf: URL(fileURLWithPath: try #require(back.output)), encoding: .utf8) == Self.srt)
    }

    @Test("ASS: commas stay in the text, override tags go, \\N breaks the line")
    func ass() throws {
        let text = """
            [Script Info]
            Title: test

            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            Comment: 0,0:00:00.00,0:00:01.00,Default,,0,0,0,,not shown
            Dialogue: 0,0:00:01.50,0:00:02.25,Default,,0,0,0,,{\\i1}One, two\\Nthree{\\i0}
            """
        let cues = try Subtitles.parse(text)
        #expect(cues == [Subtitles.Cue(start: 1500, end: 2250, text: "One, two\nthree")])
        #expect(try Subtitles.parse(Subtitles.ass(cues)) == cues)
        #expect(throws: ConvertError.self) { try Subtitles.parse("1\n00:00:xx,000 --> 00:00:02,000\nBad\n") }
    }

    @Test("A blank line inside cue text doesn't split the cue when written; style fields lose commas")
    func blankLines() throws {
        let cues = [Subtitles.Cue(start: 0, end: 1000, text: "One\n\n  \r\nTwo"), Subtitles.Cue(start: 1000, end: 2000, text: "Three")]
        let expected = [Subtitles.Cue(start: 0, end: 1000, text: "One\nTwo"), Subtitles.Cue(start: 1000, end: 2000, text: "Three")]
        #expect(try Subtitles.parse(Subtitles.srt(cues)) == expected)
        #expect(try Subtitles.parse(Subtitles.vtt(cues)) == expected)
        #expect(Subtitles.assStyleField("Evil,99,&H00\nStyle: x") == "Evil99&H00Style: x")
    }

    @Test("Adding subtitles to a movie and extracting them gives the same cues")
    func addAndExtract() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mov = dir.appending(path: "clip.mov"), srt = dir.appending(path: "cues.srt"), subbed = dir.appending(path: "subbed.mp4")
        try await Fixture.clip(mov, seconds: 3)
        try Self.srt.write(to: srt, atomically: true, encoding: .utf8)
        try await SubtitleConverter.add(srt, to: mov, output: subbed, fileType: .mp4)
        #expect(try await AVURLAsset(url: subbed).loadTracks(withMediaType: .subtitle).count == 1)

        let result = await Engine.run(ConvertRequest(inputs: [subbed], target: .srt, outputDirectory: dir.appending(path: "out"))).results[
            0]
        #expect(result.status == .ok, "\(String(describing: result.error))")
        #expect(result.method == "extract")
        #expect(try String(contentsOf: URL(fileURLWithPath: try #require(result.output)), encoding: .utf8) == Self.srt)

        let none = await Engine.run(ConvertRequest(inputs: [mov], target: .vtt)).results[0]
        #expect(none.error?.code == .unsupportedInput)
    }

    @Test("Adding subtitles keeps the movie's own subtitle and chapter tracks")
    func addKeepsTracks() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mov = dir.appending(path: "clip.mov"), srt = dir.appending(path: "cues.srt")
        let first = dir.appending(path: "first.mov"), second = dir.appending(path: "second.mov")
        try await Fixture.clip(mov, seconds: 2)
        try Self.srt.write(to: srt, atomically: true, encoding: .utf8)
        let span = { (a: Double, b: Double) in
            CMTimeRange(start: CMTime(seconds: a, preferredTimescale: 600), end: CMTime(seconds: b, preferredTimescale: 600))
        }
        try await CompositionEncoder.addText(
            to: mov, subtitles: [TimedText(text: "Bonjour", range: span(0, 2))],
            chapters: [TimedText(text: "Opening", range: span(0, 1)), TimedText(text: "Ending", range: span(1, 2))],
            language: "fr-FR", output: first, fileType: .mov)
        try await SubtitleConverter.add(srt, to: first, output: second)

        let asset = AVURLAsset(url: second)
        let subtitles = try await asset.loadTracks(withMediaType: .subtitle)
        #expect(subtitles.count == 2)
        var languages: Set<String?> = []
        for track in subtitles { languages.insert(try await track.load(.languageCode)) }
        #expect(languages == ["fra", "eng"])
        let chapters = try await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["fr"])
        #expect(chapters.count == 2, "chapters survive: \(chapters.count)")
    }

    @Test("The subtitles.add tool pairs one subtitles file with each movie, next to the movie")
    func addTool() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mov = dir.appending(path: "clip.mov"), srt = dir.appending(path: "cues.srt")
        try await Fixture.clip(mov, seconds: 2)
        try Self.srt.write(to: srt, atomically: true, encoding: .utf8)
        #expect(SubtitleTools.all.map(\.id) == ["subtitles.add", "subtitles.burnIn"])
        let outputs = try await SubtitleTools.add.run([srt, mov], [:])
        #expect(outputs.map(\.lastPathComponent) == ["clip subtitled.mov"])
        #expect(try await AVURLAsset(url: outputs[0]).loadTracks(withMediaType: .subtitle).count == 1)
        await #expect(throws: ConvertError.self) { try await SubtitleTools.burnIn.run([mov, mov], [:]) }
    }

    @Test("Burning in draws the cue into the bottom of the picture")
    func burnIn() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mov = dir.appending(path: "clip.mov"), srt = dir.appending(path: "cues.srt"), burned = dir.appending(path: "burned.mov")
        try await Fixture.clip(mov, seconds: 2, audio: false)
        try "1\n00:00:00,000 --> 00:00:02,000\nWWWWWWWW\n".write(to: srt, atomically: true, encoding: .utf8)
        try await SubtitleConverter.burnIn(srt, into: mov, output: burned)

        let before = try await frame(mov, at: 1), after = try await frame(burned, at: 1)
        let bottom = difference(before, after, rows: 0.82..<0.92), top = difference(before, after, rows: 0.05..<0.3)
        #expect(bottom > 40, "caption band changes the bottom (\(bottom))")
        #expect(top < 12, "the rest of the picture is kept (\(top))")
    }

    private func frame(_ url: URL, at seconds: Double) async throws -> [UInt8] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        var pixels = [UInt8](repeating: 0, count: 640 * 360 * 4)
        let context = CGContext(
            data: &pixels, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 640 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: 640, height: 360))
        return pixels
    }

    /// Mean absolute difference over the middle of the given rows (0 is the top), where the caption sits.
    private func difference(_ a: [UInt8], _ b: [UInt8], rows: Range<Double>) -> Double {
        var total = 0, count = 0
        for y in Int(rows.lowerBound * 360)..<Int(rows.upperBound * 360) {
            for x in 260..<380 {
                for c in 0..<3 {
                    let i = (y * 640 + x) * 4 + c
                    total += abs(Int(a[i]) - Int(b[i]))
                    count += 1
                }
            }
        }
        return Double(total) / Double(count)
    }
}
