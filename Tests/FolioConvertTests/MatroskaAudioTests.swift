import AVFoundation  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import Testing

@testable import FolioConvert

/// Audio codecs Folio can't encode itself, from tiny ffmpeg-made files (Support/MatroskaFixtures).
@Suite("Matroska audio", .timeLimit(.minutes(1)))
struct MatroskaAudioTests {
    /// Decoded PCM frames in a file's first audio track, and where the first buffer starts.
    private func decoded(_ url: URL) async throws -> (frames: Int, start: Double) {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        reader.add(output)
        reader.startReading()
        var frames = 0
        var start: Double?
        while let buffer = output.copyNextSampleBuffer() {
            frames += CMSampleBufferGetNumSamples(buffer)
            if start == nil { start = buffer.presentationTimeStamp.seconds }
        }
        #expect(reader.status == .completed)
        return (frames, start ?? -1)
    }

    @Test("Vorbis is decoded by AudioToolbox: copied into MOV as is, and encoded to AAC for m4a")
    func vorbis() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appending(path: "sine.mkv")
        try MatroskaFixtures.vorbis.write(to: mkv)
        let track = try #require(try MatroskaDemuxer(url: mkv).tracks.first)
        #expect(track.codecID == "A_VORBIS" && CodecConfig.description(track) != nil)

        let mov = await Engine.run(ConvertRequest(inputs: [mkv], target: .mov, quality: .lossless)).results[0]
        #expect(mov.status == .ok && mov.method == "remux", "\(String(describing: mov.error))")
        #expect(mov.verification?.passed == true)

        let m4a = await Engine.run(ConvertRequest(inputs: [mkv], target: .m4a, outputDirectory: dir.appending(path: "out"))).results[0]
        #expect(m4a.status == .ok, "\(String(describing: m4a.error))")
        let output = URL(filePath: try #require(m4a.output))
        let format = try await AVURLAsset(url: output).loadTracks(withMediaType: .audio)[0].load(.formatDescriptions)[0]
        #expect(CMFormatDescriptionGetMediaSubType(format) == kAudioFormatMPEG4AAC)
        // ffmpeg decodes 13,248 frames (0.3 s at 44.1 kHz); AAC priming and padding move that by under a packet or two.
        let (frames, _) = try await decoded(output)
        #expect(abs(frames - 13_248) < 2048, "\(frames)")
    }

    @Test("Vorbis sound into mp4: the picture is copied as is and only the sound becomes AAC")
    func vorbisToMP4() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mov = dir.appending(path: "clip.mov")
        try await Fixture.clip(mov, seconds: 1, width: 160, height: 90, audio: false)
        var source = try await EBMLWriter.read(mov)
        let vorbis = try MatroskaDemuxer(EBMLReader(data: MatroskaFixtures.vorbis))
        let track = try #require(vorbis.tracks.first)
        (source.audioCodec, source.asc, source.rate, source.channels) = ("A_VORBIS", track.codecPrivate, track.sampleRate, track.channels)
        while let frame = try vorbis.next() {
            let t = Double(frame.time) / 1e9
            source.audio.append(EBMLWriter.Sample(data: frame.data, pts: t, dts: t, key: true))
        }
        let mkv = dir.appending(path: "clip.mkv")
        try EBMLWriter.mkv(source, EBMLWriter.Options(lacing: .none)).write(to: mkv)

        let result = await Engine.run(ConvertRequest(inputs: [mkv], target: .mp4)).results[0]
        #expect(result.status == .ok, "\(String(describing: result.error))")
        #expect(result.method == "remux" && result.fidelity == .lossy)
        #expect(result.details["video_codec"] == "h264" && result.details["audio_codec"] == "aac")
        #expect(result.verification?.passed == true, "\(String(describing: result.verification))")
        let output = URL(filePath: try #require(result.output))
        #expect(try await MediaVerify.digests(output, types: [.video]) == MediaVerify.digests(mov, types: [.video]))
        let sound = try await AVURLAsset(url: output).loadTracks(withMediaType: .audio)[0].load(.formatDescriptions)[0]
        #expect(CMFormatDescriptionGetMediaSubType(sound) == kAudioFormatMPEG4AAC)
    }

    @Test("Opus padding is trimmed at both ends: the 312 pre-skip samples and the last packet's DiscardPadding don't play")
    func opusCodecDelay() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appending(path: "sine.mkv")
        try MatroskaFixtures.opus.write(to: mkv)
        let demuxer = try MatroskaDemuxer(url: mkv)
        #expect(demuxer.tracks.first?.codecDelay == 6_500_000)
        var samples = 0
        var padding: [Int64] = []
        while let frame = try demuxer.next() {
            samples += CodecConfig.opusSamples(frame.data) ?? 0
            padding.append(frame.discard)
        }
        // ffmpeg pads the last packet by 13.5 ms (648 samples at 48 kHz) and says so in its BlockGroup.
        #expect(padding.last == 13_500_000 && padding.dropLast().allSatisfy { $0 == 0 })

        let out = dir.appending(path: "sine.mov")
        let copied = try Remux.run(mkv, to: out, type: .mov, keep: [.audio], strict: true, cancel: .init(), progress: { _ in })
        #expect(Remux.compare(copied.digests, try Remux.digests(out)).passed)
        let (frames, start) = try await decoded(out)
        #expect(start == 0)
        // Every packet's samples minus the pre-skip and the padding, less what the MOV's 1/600 s edit rounds off.
        #expect(frames <= samples - 312 - 648 && frames > samples - 312 - 648 - 80, "\(frames) of \(samples)")
    }
}
