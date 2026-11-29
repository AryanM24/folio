import AVFoundation  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import Testing

@testable import FolioConvert

@Suite("Matroska", .timeLimit(.minutes(2)))
struct MatroskaTests {
    /// An H.264 + AAC movie made by AVAssetWriter, and its samples read back for the EBML writer.
    private func source(_ dir: URL) async throws -> (URL, EBMLWriter.Source) {
        let mov = dir.appending(path: "clip.mov")
        try await Fixture.clip(mov, seconds: 2, width: 320, height: 180)
        return (mov, try await EBMLWriter.read(mov))
    }

    @Test("mkv → mp4 copies every H.264 and AAC sample: hashes match the original movie")
    func mkvToMP4() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (mov, source) = try await source(dir)
        let mkv = dir.appending(path: "clip.mkv")
        try EBMLWriter.mkv(source).write(to: mkv)

        let result = await Engine.run(ConvertRequest(inputs: [mkv], target: .mp4, quality: .lossless)).results[0]
        #expect(result.status == .ok, "\(String(describing: result.error))")
        #expect(result.method == "remux")
        #expect(result.fidelity == .lossless)
        #expect(result.verification?.passed == true, "\(String(describing: result.verification))")
        #expect(result.details["video_codec"] == "h264")
        #expect(result.details["audio_codec"] == "aac")
        let output = URL(filePath: try #require(result.output))
        let original = try await MediaVerify.digests(mov, types: [.video, .audio])
        #expect(try await MediaVerify.digests(output, types: [.video, .audio]) == original)
        #expect(original.map(\.samples) == [source.video.count, source.audio.count])
        guard case .double(let seconds) = result.details["duration_s"] else { Issue.record("no duration"); return }
        #expect(abs(seconds - 2) < 0.1, "timestamps survive the trip: \(seconds) s")
    }

    /// macOS 26's MP4 writer stored priming packets of its own in front of copied AAC that wasn't marked as primed.
    @Test("mkv → mp4 keeps every AAC packet as is: none added, none dropped")
    func mp4AudioPackets() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (_, source) = try await source(dir)
        let mkv = dir.appending(path: "clip.mkv")
        try EBMLWriter.mkv(source).write(to: mkv)
        let out = dir.appending(path: "clip.mp4")
        _ = try Remux.run(mkv, to: out, type: .mp4, keep: [.audio], strict: true, cancel: .init(), progress: { _ in })
        // The sizes the file stores, from its sample table: a playback reader adds a preroll packet on macOS 26.
        let track = try await AVURLAsset(url: out).loadTracks(withMediaType: .audio)[0]
        let cursor = try #require(track.makeSampleCursorAtFirstSampleInDecodeOrder())
        var got: [Int] = []
        repeat { got.append(Int(cursor.currentSampleStorageRange.length)) } while cursor.stepInDecodeOrder(byCount: 1) == 1
        let want = source.audio.map(\.data.count)
        #expect(got == want, "got \(got.count): \(got.prefix(5)) … \(got.suffix(3)); want \(want.count): \(want.prefix(5)) …")
    }

    @Test("webm with unknown sizes, EBML lacing, Tracks last and subtitles → mov, samples identical")
    func webmToMOV() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (mov, source) = try await source(dir)
        let webm = dir.appending(path: "clip.webm")
        let options = EBMLWriter.Options(docType: "webm", lacing: .ebml, unknownSizes: true, tracksLast: true, subtitles: true)
        try EBMLWriter.mkv(source, options).write(to: webm)

        let result = await Engine.run(ConvertRequest(inputs: [webm], target: .mov, quality: .lossless)).results[0]
        #expect(result.status == .ok, "\(String(describing: result.error))")
        #expect(result.method == "remux")
        #expect(result.verification?.passed == true, "\(String(describing: result.verification))")
        #expect(result.dropped.contains("subtitles"))
        let output = URL(filePath: try #require(result.output))
        #expect(try await MediaVerify.digests(output, types: [.video, .audio]) == MediaVerify.digests(mov, types: [.video, .audio]))
    }

    @Test("inspect reports tracks, codecs, duration, and whether an MP4 remux is lossless")
    func inspect() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (_, source) = try await source(dir)
        let mkv = dir.appending(path: "clip.mkv")
        try EBMLWriter.mkv(source, EBMLWriter.Options(subtitles: true)).write(to: mkv)

        let meta = try await VideoConverter.inspect(mkv, format: .mkv)
        #expect(meta["container"] == "matroska")
        #expect(meta["video_codec"] == "h264")
        #expect(meta["audio_codec"] == "aac")
        #expect(meta["width"] == 320)
        #expect(meta["mp4_remux_lossless"] == true)
        #expect(meta["dropped_on_mp4_remux"] == .array(["subtitles (srt)"]))
        guard case .array(let tracks) = meta["tracks"], case .double(let duration) = meta["duration_s"] else {
            Issue.record("no tracks or duration: \(meta)")
            return
        }
        #expect(tracks.count == 3)
        #expect(abs(duration - 2) < 0.1)

        let targets = VideoConverter.targets(from: .mkv)
        #expect(Set(targets.map(\.to)) == [.mp4, .mov, .m4v, .m4a, .wav, .gif])
        #expect(targets.first { $0.to == .mp4 }?.losslessAvailable == true)
        #expect(VideoConverter.targets(from: .webm) == targets)
    }

    @Test("Other targets go through a temporary MOV: m4a copies the AAC, small re-encodes to HEVC")
    func throughVideoConverter() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (_, source) = try await source(dir)
        let mkv = dir.appending(path: "clip.mkv")
        try EBMLWriter.mkv(source).write(to: mkv)

        let sound = await Engine.run(ConvertRequest(inputs: [mkv], target: .m4a, quality: .lossless)).results[0]
        #expect(sound.status == .ok, "\(String(describing: sound.error))")
        #expect(sound.method == "extract")
        #expect(sound.verification?.passed == true, "\(String(describing: sound.verification))")

        let small = await Engine.run(ConvertRequest(inputs: [mkv], target: .mp4, quality: .small, verify: true)).results[0]
        #expect(small.status == .ok, "\(String(describing: small.error))")
        #expect(small.method == "transcode")
        #expect(small.details["video_codec"] == "hevc")
        #expect(small.verification?.passed == true, "\(String(describing: small.verification))")
        // No stray temporary MOV left next to the outputs.
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(!names.contains { $0.hasPrefix(".folio-") })
    }

    private func atom(_ format: CMFormatDescription?, _ name: String) -> Data? {
        guard let format else { return nil }
        let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
        return (atoms as? [String: Any])?[name] as? Data
    }

    @Test("AV1 and HEVC: CodecPrivate becomes the av1C / hvcC atom as is; a damaged one is refused")
    func av1AndHEVC() {
        var av1 = MatroskaTrack()
        av1.codecID = "V_AV1"
        av1.width = 1920
        av1.height = 1080
        av1.codecPrivate = Data([0x81, 0x08, 0x0C, 0x00, 0x0A, 0x0B, 0x00, 0x00, 0x00, 0x42])
        let format = CodecConfig.description(av1)
        #expect(format.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_AV1)
        #expect(atom(format, "av1C") == av1.codecPrivate)
        #expect(format.map(CMVideoFormatDescriptionGetDimensions)?.width == 1920)
        av1.codecPrivate = Data([0x01, 0x08])
        #expect(CodecConfig.description(av1) == nil)

        var hevc = MatroskaTrack()
        hevc.codecID = "V_MPEGH/ISO/HEVC"
        hevc.width = 640
        hevc.height = 360
        hevc.codecPrivate = Data([1] + [UInt8](repeating: 0x11, count: 22) + [0])
        #expect(CodecConfig.description(hevc).map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_HEVC)
        #expect(atom(CodecConfig.description(hevc), "hvcC") == hevc.codecPrivate)
        hevc.codecPrivate = Data([1, 2, 3])
        #expect(CodecConfig.description(hevc) == nil)
    }

    @Test("VP9 without CodecPrivate: vpcC comes from Colour (10-bit BT.2020 PQ → profile 2); features override")
    func vp9() {
        var vp9 = MatroskaTrack()
        vp9.codecID = "V_VP9"
        vp9.width = 1920
        vp9.height = 1080
        vp9.bitDepth = 10
        vp9.chromaHorz = 1
        vp9.chromaVert = 1
        vp9.primaries = 9
        vp9.transfer = 16
        vp9.matrix = 9
        vp9.range = 1
        let format = CodecConfig.description(vp9)
        #expect(format.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_VP9)
        #expect(atom(format, "vpcC") == Data([1, 0, 0, 0, 2, 40, 0xA0, 9, 16, 9, 0, 0]))
        let primaries = format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) }
        #expect(primaries as? String == kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)

        // CodecPrivate features: profile 1, level 4.1, 8-bit, chroma 1 (4:2:0 colocated), full range.
        vp9.codecPrivate = Data([1, 1, 1, 2, 1, 41, 3, 1, 8, 4, 1, 1])
        vp9.range = 2
        #expect(atom(CodecConfig.description(vp9), "vpcC") == Data([1, 0, 0, 0, 1, 41, 0x83, 9, 16, 9, 0, 0]))

        // Nothing known at all: 8-bit 4:2:0 profile 0, colour "unspecified" (2).
        var bare = MatroskaTrack()
        bare.codecID = "V_VP9"
        bare.width = 640
        bare.height = 360
        #expect(CodecConfig.vpcC(bare) == Data([1, 0, 0, 0, 0, 21, 0x80, 2, 2, 2, 0, 0]))
    }

    private func cookie(_ format: CMFormatDescription?) -> Data? {
        guard let format else { return nil }
        var size = 0
        return CMAudioFormatDescriptionGetMagicCookie(format, sizeOut: &size).map { Data(bytes: $0, count: size) }
    }

    @Test("Audio cookies match what CoreAudio writes: esds for AAC, OpusHead, a dfLa box for FLAC, Xiph headers for Vorbis")
    func audioConfigs() {
        var aac = MatroskaTrack()
        aac.codecID = "A_AAC"
        aac.sampleRate = 48_000
        aac.channels = 2
        aac.codecPrivate = Data([0x11, 0x90])
        #expect(
            cookie(CodecConfig.description(aac))
                == Data([
                    0x03, 0x80, 0x80, 0x80, 0x22, 0, 0, 0, 0x04, 0x80, 0x80, 0x80, 0x14, 0x40, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                    0x05, 0x80, 0x80, 0x80, 0x02, 0x11, 0x90, 0x06, 0x80, 0x80, 0x80, 0x01, 0x02,
                ]))
        aac.codecID = "A_AAC/MPEG4/LC"
        aac.codecPrivate = Data()
        #expect(CodecConfig.audioSpecificConfig(aac) == Data([0x11, 0x90]))

        var opus = MatroskaTrack()
        opus.codecID = "A_OPUS"
        opus.codecPrivate = Data("OpusHead".utf8) + Data([1, 2, 0x38, 0x01, 0x80, 0xBB, 0, 0, 0, 0, 0])
        let format = CodecConfig.description(opus)
        #expect(cookie(format) == opus.codecPrivate)
        #expect(format.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame } == 2)
        #expect(CodecConfig.opusSamples(Data([0xFC])) == 960)  // CELT 20 ms, one frame
        #expect(CodecConfig.opusSamples(Data([0x1B, 0x02])) == 5760)  // SILK 60 ms, code 3 with 2 frames

        var flac = MatroskaTrack()
        flac.codecID = "A_FLAC"
        // STREAMINFO: blocks 4096, 44.1 kHz, 2 channels, 16 bits.
        let info: [UInt8] = [0x10, 0, 0x10, 0, 0, 0, 0, 0, 0, 0, 0x0A, 0xC4, 0x42, 0xF0] + [UInt8](repeating: 0, count: 20)
        flac.codecPrivate = Data("fLaC".utf8) + Data([0x80, 0, 0, 34] + info)
        let flacFormat = CodecConfig.description(flac)
        #expect(cookie(flacFormat) == Data([0, 0, 0, 50] + Array("dfLa".utf8) + [0, 0, 0, 0, 0x80, 0, 0, 34] + info))
        let asbd = flacFormat.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        #expect(asbd?.mSampleRate == 44_100)
        #expect(asbd?.mChannelsPerFrame == 2)
        #expect(asbd?.mFormatFlags == 1)

        // Vorbis: the Xiph-laced headers are the cookie, as is; a CodecPrivate that isn't laced is refused.
        var vorbis = MatroskaTrack()
        vorbis.codecID = "A_VORBIS"
        vorbis.sampleRate = 44_100
        vorbis.codecPrivate = Data([2, 30, 60])
        #expect(cookie(CodecConfig.description(vorbis)) == vorbis.codecPrivate)
        vorbis.codecPrivate = Data([1, 30, 60])
        #expect(CodecConfig.description(vorbis) == nil)
    }

    @Test("Xiph, EBML and fixed-size lacing split a block back into its frames")
    func lacing() throws {
        let frames = [Data(repeating: 1, count: 300), Data(repeating: 2, count: 7), Data(repeating: 3, count: 520), Data([4])]
        for (lacing, mode) in [(EBMLWriter.Lacing.xiph, 1), (.ebml, 3)] {
            let block = EBMLWriter.block(track: 1, relative: -5, key: true, frames: frames, lacing: lacing)
            #expect(block[3] >> 1 & 3 == UInt8(mode))
            let ranges = try MatroskaDemuxer.lace(block, from: 4, mode: mode)
            #expect(ranges.map { block.subdata(in: $0) } == frames)
        }
        let even = [Data(repeating: 7, count: 10), Data(repeating: 8, count: 10), Data(repeating: 9, count: 10)]
        let fixed = EBMLWriter.block(track: 1, relative: 0, key: false, frames: even, lacing: .fixed)
        #expect(try MatroskaDemuxer.lace(fixed, from: 4, mode: 2).map { fixed.subdata(in: $0) } == even)
        #expect(throws: ConvertError.self) { try MatroskaDemuxer.lace(fixed.dropLast(), from: 4, mode: 2) }
        #expect(throws: ConvertError.self) { try MatroskaDemuxer.lace(Data([0x81, 0, 0, 2, 5, 255]), from: 4, mode: 1) }
    }

    /// SplitMix64: the same "random" cuts and flips on every run.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Reads every frame; only CORRUPT_INPUT (or UNSUPPORTED_INPUT for a mangled DocType) may come out.
    private func demuxAll(_ data: Data) -> ConvertError.Code? {
        do {
            let demuxer = try MatroskaDemuxer(EBMLReader(data: data))
            while try demuxer.next() != nil {}
            for track in demuxer.tracks { _ = CodecConfig.description(track) }
            return nil
        } catch let error as ConvertError {
            return error.code
        } catch {
            Issue.record("unexpected error \(error)")
            return .internal
        }
    }

    @Test("Random truncations and byte flips give CORRUPT_INPUT, never a crash")
    func fuzz() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (_, source) = try await source(dir)
        let sized = EBMLWriter.mkv(source)
        let live = EBMLWriter.mkv(source, EBMLWriter.Options(docType: "webm", lacing: .ebml, unknownSizes: true, tracksLast: true))
        #expect(demuxAll(sized) == nil)
        #expect(demuxAll(live) == nil)
        var random = Seeded(state: 0x464F_4C49_4F)
        for data in [sized, live] {
            for _ in 0..<150 {
                let cut = Int.random(in: 0..<data.count, using: &random)
                let code = demuxAll(data.prefix(cut))
                // A sized segment knows it's cut short; an unknown-size one may end cleanly between elements.
                #expect(code == .corruptInput || (code == nil && data == live), "cut at \(cut): \(String(describing: code))")
            }
            for _ in 0..<150 {
                var damaged = data
                for _ in 0..<Int.random(in: 1...4, using: &random) {
                    damaged[Int.random(in: 0..<damaged.count, using: &random)] = UInt8.random(in: 0...255, using: &random)
                }
                let code = demuxAll(damaged)
                #expect(code == nil || code == .corruptInput || code == .unsupportedInput)
            }
        }

        // Empty frames (a zero-length block, an empty lace) are skipped or refused, never a crash.
        var hollow = source
        for i in hollow.video.indices where i % 5 == 2 { hollow.video[i].data = Data() }
        for i in hollow.audio.indices where i % 3 == 1 { hollow.audio[i].data = Data() }
        let empty = dir.appending(path: "empty-frames.mkv")
        try EBMLWriter.mkv(hollow).write(to: empty)
        _ = demuxAll(try Data(contentsOf: empty))
        do {
            _ = try Remux.run(
                empty, to: dir.appending(path: "empty-frames.mov"), type: .mov, keep: [.video, .audio], strict: false, cancel: .init(),
                progress: { _ in })
        } catch {
            #expect(error is ConvertError, "\(error)")
        }

        let cut = dir.appending(path: "cut.mkv")
        try sized.prefix(sized.count * 2 / 3).write(to: cut)
        let result = await Engine.run(ConvertRequest(inputs: [cut], target: .mp4, quality: .lossless)).results[0]
        #expect(result.status == .failed)
        #expect(result.error?.code == .corruptInput)
        let inspected = await #expect(throws: ConvertError.self) { try await VideoConverter.inspect(cut, format: .mkv) }
        #expect(inspected?.code == .corruptInput)
    }
}

extension MatroskaTests {
    /// 256 KB of laces, 255 frames to a block: empty ones, then one byte each.
    /// Blocks take turns among `tracks` video tracks.
    private func laced(_ size: Int, tracks: Int = 1) -> Data {
        typealias W = EBMLWriter
        let header = W.master(MKV.ebml, [W.string(MKV.docType, "matroska")])
        let entries = (1...tracks).map { n in
            W.master(
                MKV.trackEntry,
                [
                    W.uint(MKV.trackNumber, UInt64(n)), W.uint(MKV.trackType, 1), W.string(MKV.codecID, "V_MPEG4/ISO/AVC"),
                    W.element(MKV.codecPrivate, Data([1, 0x64, 0, 0x1F, 0xFF, 0xE0, 0])),
                    W.master(MKV.video, [W.uint(MKV.pixelWidth, 16), W.uint(MKV.pixelHeight, 16)]),
                ])
        }
        let frames = Array(repeating: Data(repeating: 0, count: size), count: 255)
        let blocks = (1...tracks).map {
            W.element(MKV.simpleBlock, W.block(track: UInt64($0), relative: 0, key: true, frames: frames, lacing: .xiph))
        }
        let count = 262_144 / blocks[0].count
        let cluster = W.master(MKV.cluster, [W.uint(MKV.timestamp, 0)] + (0..<count).map { blocks[$0 % tracks] })
        return header + W.element(MKV.segment, W.master(MKV.tracks, entries) + cluster)
    }

    @Test("Millions of tiny laces fail fast as CORRUPT_INPUT or TOO_LARGE, without a huge allocation")
    func lacedFlood() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for size in [0, 1] {
            let mkv = dir.appending(path: "flood\(size).mkv")
            try laced(size).write(to: mkv)
            let clock = ContinuousClock(), start = clock.now
            let result = await Engine.run(ConvertRequest(inputs: [mkv], target: .mov, quality: .lossless)).results[0]
            #expect(result.status == .failed)
            #expect([.corruptInput, .tooLarge].contains(result.error?.code), "\(String(describing: result.error))")
            #expect(clock.now - start < .seconds(60))  // ~1 s alone; the clock also counts queueing behind other suites
        }
        // Many tracks share one limit: 8 tracks of 4-byte frames each stay under it alone, not together; 65 tracks is too many.
        for (size, tracks) in [(4, 8), (1, 65)] {
            let mkv = dir.appending(path: "tracks\(tracks).mkv")
            try laced(size, tracks: tracks).write(to: mkv)
            let result = await Engine.run(ConvertRequest(inputs: [mkv], target: .mov, quality: .lossless)).results[0]
            #expect(result.error?.code == .tooLarge, "\(tracks) tracks: \(String(describing: result.error))")
        }
        #expect(throws: ConvertError.self) { try MatroskaDemuxer.lace(Data([1]), from: 0, mode: 2) }
    }

    @Test("DisplayWidth and DisplayHeight become the pixel aspect ratio: anamorphic PAL 720×576 shown at 1024×576 is 64:45")
    func pixelAspect() throws {
        var track = MatroskaTrack()
        (track.codecID, track.width, track.height) = ("V_MPEG4/ISO/AVC", 720, 576)
        track.codecPrivate = Data([1, 0x64, 0, 0x1F, 0xFF, 0xE0, 0])
        #expect(CodecConfig.pixelAspect(track) == nil)
        (track.displayWidth, track.displayHeight) = (720, 576)
        #expect(CodecConfig.pixelAspect(track) == nil, "square pixels need no ratio")
        (track.displayWidth, track.displayHeight) = (16, 9)  // DisplayUnit 3: only the shape
        #expect(CodecConfig.pixelAspect(track)! == (64, 45))
        // A crafted file's sizes: no crash, and no ratio.
        for (w, h) in [(Int.max, Int.max), (Int.max, 1), (65536, 576), (0, 576)] {
            (track.displayWidth, track.displayHeight) = (w, h)
            #expect(CodecConfig.pixelAspect(track) == nil)
            let format = try #require(CodecConfig.description(track))
            #expect(CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio) == nil)
        }
        (track.displayWidth, track.displayHeight) = (1024, 576)
        let format = try #require(CodecConfig.description(track))
        let par = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio) as? [String: Int]
        #expect(par?[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String] == 64)
        #expect(par?[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String] == 45)
    }

    /// late: plain I P P for the first 20 frames, then decode order P B B B, deeper than anything at the start.
    @Test("Reordered frames: decode times are rebuilt from presentation times, so B-frame order survives", arguments: [false, true])
    func reordering(late: Bool) async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mov = dir.appending(path: "clip.mov")
        try await Fixture.clip(mov, seconds: late ? 2 : 1, width: 160, height: 90, audio: false)
        var source = try await EBMLWriter.read(mov)
        let shown = source.video.map(\.pts)
        if late {
            for i in stride(from: 20, to: source.video.count - 3, by: 4) {
                for (j, from) in [3, 0, 1, 2].enumerated() { source.video[i + j].pts = shown[i + from] }
            }
        } else {
            // Decode order I P B, P B …: swap each pair of presentation times after the first frame.
            for i in source.video.indices where i % 2 == 1 && i + 1 < source.video.count {
                source.video[i].pts = shown[i + 1]
                source.video[i + 1].pts = shown[i]
            }
        }
        let mkv = dir.appending(path: "reordered.mkv")
        try EBMLWriter.mkv(source).write(to: mkv)
        let out = dir.appending(path: "reordered.mov")
        let copied = try Remux.run(mkv, to: out, type: .mov, keep: [.video], strict: true, cancel: .init(), progress: { _ in })
        #expect(Remux.compare(copied.digests, try Remux.digests(out)).passed)

        let asset = AVURLAsset(url: out)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try await asset.loadTracks(withMediaType: .video)[0], outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var times: [(pts: Double, dts: Double)] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(buffer) > 0 else { continue }  // edit-list markers carry no frame
            times.append((buffer.presentationTimeStamp.seconds, buffer.decodeTimeStamp.seconds))
        }
        #expect(times.count == shown.count)
        #expect(zip(times, times.dropFirst()).allSatisfy { $0.dts < $1.dts }, "decode times increase")
        #expect(times.allSatisfy { $0.dts <= $0.pts + 1e-6 }, "nothing decodes after it's shown: \(times.prefix(6)) src \(shown.prefix(6))")
        #expect(times.contains { $0.dts < $0.pts - 1e-6 })
        // Shown order survives, to within Matroska's 1 ms timestamp grid.
        let got = times.map { $0.pts - times[0].pts }, want = source.video.map { $0.pts - source.video[0].pts }
        #expect(got.count == want.count && zip(got, want).allSatisfy { abs($0 - $1) < 0.0015 }, "\(got) vs \(want)")
    }
}

/// Remux speed on a long file. Run with FOLIO_BENCH=1.
@Suite("Matroska benchmarks", .enabled(if: ProcessInfo.processInfo.environment["FOLIO_BENCH"] != nil))
struct MatroskaBenchmarks {
    @Test func tenMinutes() async throws {
        let dir = try Fixture.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mov = dir.appending(path: "clip.mov")
        try await Fixture.clip(mov, seconds: 2, width: 320, height: 180)
        let clip = try await EBMLWriter.read(mov)
        var long = clip
        long.video = []
        long.audio = []
        let length = 2.0
        for i in 0..<300 {
            let offset = Double(i) * length
            long.video += clip.video.map { EBMLWriter.Sample(data: $0.data, pts: $0.pts + offset, dts: $0.dts + offset, key: $0.key) }
            long.audio += clip.audio.filter { $0.pts < length }.map {
                EBMLWriter.Sample(data: $0.data, pts: $0.pts + offset, dts: $0.dts + offset, key: true)
            }
        }
        let mkv = dir.appending(path: "long.mkv")
        try EBMLWriter.mkv(long).write(to: mkv)
        let clock = ContinuousClock()
        let start = clock.now
        let result = await Engine.run(ConvertRequest(inputs: [mkv], target: .mp4, quality: .lossless)).results[0]
        let elapsed = clock.now - start
        #expect(result.status == .ok, "\(String(describing: result.error))")
        print("MKV remux: 10 min, \(long.video.count + long.audio.count) frames, \(Engine.fileSize(mkv) / 1_000_000) MB in \(elapsed)")
    }
}
