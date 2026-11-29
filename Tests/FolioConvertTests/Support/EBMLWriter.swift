import AVFoundation  // not Foundation: this target also builds files that import Testing

@testable import FolioConvert

/// A test-only Matroska muxer: just enough EBML to wrap the samples of an AVAssetWriter-made movie,
/// with switches for the layouts real muxers produce (lacing, BlockGroups, unknown sizes, Tracks last).
enum EBMLWriter {
    enum Lacing { case none, xiph, ebml, fixed }

    struct Options {
        var docType = "matroska"
        var lacing = Lacing.xiph
        /// Unknown-size Segment and Clusters, as live recorders write them.
        var unknownSizes = false
        /// Tracks after the Clusters, found through the SeekHead.
        var tracksLast = false
        var subtitles = false
    }

    struct Sample {
        var data: Data
        var pts: Double
        var dts: Double
        var key: Bool
    }

    /// What the writer needs from the source movie: H.264 config, AAC config and every sample in decode order.
    struct Source {
        var avcC = Data()
        var width = 0, height = 0
        /// The sound's CodecID; `asc` is its CodecPrivate.
        var audioCodec = "A_AAC"
        var asc = Data()
        var rate = 48_000.0
        var channels = 2
        var video: [Sample] = []
        var audio: [Sample] = []
    }

    // MARK: EBML primitives

    static func id(_ value: UInt32) -> Data {
        var bytes: [UInt8] = []
        var v = value
        while v > 0 {
            bytes.insert(UInt8(v & 0xFF), at: 0)
            v >>= 8
        }
        return Data(bytes)
    }

    /// The shortest vint that holds n (all ones is reserved for "unknown").
    static func vint(_ n: UInt64) -> Data {
        var length = 1
        while length < 8, n >= (UInt64(1) << (7 * UInt64(length))) - 1 { length += 1 }
        var bytes = (0..<length).map { UInt8(truncatingIfNeeded: n >> (8 * UInt64(length - 1 - $0))) }
        bytes[0] |= UInt8(0x80) >> UInt8(length - 1)
        return Data(bytes)
    }

    static let unknown = Data([0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])

    static func element(_ id: UInt32, _ payload: Data) -> Data { Self.id(id) + vint(UInt64(payload.count)) + payload }
    static func master(_ id: UInt32, _ children: [Data]) -> Data { element(id, children.reduce(Data(), +)) }
    static func string(_ id: UInt32, _ value: String) -> Data { element(id, Data(value.utf8)) }
    static func float(_ id: UInt32, _ value: Double) -> Data { element(id, withUnsafeBytes(of: value.bitPattern.bigEndian) { Data($0) }) }

    /// Big-endian; fixed: 8 bytes, so a SeekHead's size doesn't depend on the offsets it holds.
    static func uint(_ id: UInt32, _ value: UInt64, fixed: Bool = false) -> Data {
        var bytes = withUnsafeBytes(of: value.bigEndian) { Array($0) }
        while !fixed, bytes.count > 1, bytes[0] == 0 { bytes.removeFirst() }
        return element(id, Data(bytes))
    }

    /// A SimpleBlock or Block payload: track, relative timestamp, flags, then the frames in the chosen lacing.
    static func block(track: UInt64, relative: Int16, key: Bool, frames: [Data], lacing: Lacing) -> Data {
        let laced: UInt8 =
            switch lacing {
            case .none: 0
            case .xiph: 1
            case .fixed: 2
            case .ebml: 3
            }
        let mode = frames.count == 1 ? 0 : laced
        var out = vint(track) + withUnsafeBytes(of: relative.bigEndian) { Data($0) }
        out.append((key ? 0x80 : 0) | mode << 1)
        guard mode != 0 else { return out + frames[0] }
        out.append(UInt8(frames.count - 1))
        let sizes = frames.dropLast().map(\.count)
        switch mode {
        case 1:
            for size in sizes {
                out += Data(repeating: 255, count: size / 255)
                out.append(UInt8(size % 255))
            }
        case 3:
            out += vint(UInt64(sizes[0]))
            for (previous, size) in zip(sizes, sizes.dropFirst()) {
                // Signed differences: one byte holds -63...63 with a bias of 63; two bytes hold -8191...8191.
                let diff = size - previous
                if abs(diff) < 63 {
                    out.append(0x80 | UInt8(diff + 63))
                } else {
                    let biased = UInt16(diff + 8191)
                    out += Data([0x40 | UInt8(biased >> 8), UInt8(biased & 0xFF)])
                }
            }
        default: break
        }
        return frames.reduce(out, +)
    }

    // MARK: Reading the source movie

    static func read(_ url: URL) async throws -> Source {
        let asset = AVURLAsset(url: url)
        var source = Source()
        let video = try await asset.loadTracks(withMediaType: .video)[0]
        let vf = try await video.load(.formatDescriptions)[0]
        let atoms =
            CMFormatDescriptionGetExtension(vf, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
            as? [String: Any]
        source.avcC = atoms?["avcC"] as? Data ?? Data()
        let size = CMVideoFormatDescriptionGetDimensions(vf)
        source.width = Int(size.width)
        source.height = Int(size.height)
        let reader = try AVAssetReader(asset: asset)
        let vo = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        reader.add(vo)
        var readers = [reader]
        var ao: AVAssetReaderTrackOutput?
        if let audio = try await asset.loadTracks(withMediaType: .audio).first {
            let af = try await audio.load(.formatDescriptions)[0]
            let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(af)!.pointee
            source.rate = asbd.mSampleRate
            source.channels = Int(asbd.mChannelsPerFrame)
            var cookieSize = 0
            let cookie =
                CMAudioFormatDescriptionGetMagicCookie(af, sizeOut: &cookieSize).map { Data(bytes: $0, count: cookieSize) } ?? Data()
            source.asc = decoderSpecificInfo(cookie)
            // Its own reader: draining one output of a shared reader can stall the other for good.
            let audioReader = try AVAssetReader(asset: asset)
            ao = AVAssetReaderTrackOutput(track: audio, outputSettings: nil)
            audioReader.add(ao!)
            audioReader.startReading()
            readers.append(audioReader)
        }
        reader.startReading()
        while let buffer = vo.copyNextSampleBuffer() {
            guard let data = try buffer.dataBuffer?.dataBytes() else { continue }
            let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[CFString: Any]]
            let key = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
            let pts = buffer.presentationTimeStamp.seconds
            let dts = buffer.decodeTimeStamp.isValid ? buffer.decodeTimeStamp.seconds : pts
            source.video.append(Sample(data: data, pts: pts, dts: dts, key: key))
        }
        while let buffer = ao?.copyNextSampleBuffer() {
            guard let data = try buffer.dataBuffer?.dataBytes() else { continue }
            var bytes = 0
            var descriptions: UnsafePointer<AudioStreamPacketDescription>?
            CMSampleBufferGetAudioStreamPacketDescriptionsPtr(buffer, packetDescriptionsPointerOut: &descriptions, sizeOut: &bytes)
            let count = bytes / MemoryLayout<AudioStreamPacketDescription>.size
            let start = buffer.presentationTimeStamp.seconds
            for i in 0..<count {
                let d = descriptions![i]
                let packet = data.subdata(in: Int(d.mStartOffset)..<Int(d.mStartOffset) + Int(d.mDataByteSize))
                let pts = start + Double(i) * 1024 / source.rate
                source.audio.append(Sample(data: packet, pts: pts, dts: pts, key: true))
            }
        }
        _ = readers  // keeps the audio reader alive while its output is drained
        return source
    }

    /// The AudioSpecificConfig inside an ES_Descriptor cookie (tag 5).
    static func decoderSpecificInfo(_ esds: Data) -> Data {
        let b = [UInt8](esds)
        var i = 0
        func length() -> Int {
            var n = 0
            for _ in 0..<4 {
                let byte = b[i]
                i += 1
                n = n << 7 | Int(byte & 0x7F)
                if byte & 0x80 == 0 { break }
            }
            return n
        }
        while i < b.count {
            let tag = b[i]
            i += 1
            let n = length()
            switch tag {
            case 0x03: i += 3  // ES_ID and flags, then nested descriptors
            case 0x04: i += 13
            case 0x05: return Data(b[i..<i + n])
            default: i += n
            }
        }
        return Data()
    }

    // MARK: Writing

    static func mkv(_ s: Source, _ o: Options = Options()) -> Data {
        let header = master(
            MKV.ebml,
            [
                uint(0x4286, 1), uint(0x42F7, 1), uint(0x42F2, 4), uint(0x42F3, 8), string(MKV.docType, o.docType), uint(0x4287, 4),
                uint(0x4285, 2),
            ])
        let duration = max(s.video.last?.pts ?? 0, s.audio.last?.pts ?? 0)
        let info = master(
            MKV.info, [uint(MKV.timestampScale, 1_000_000), float(MKV.duration, duration * 1000), string(0x4D80, "Folio tests")])
        var entries = [
            master(
                MKV.trackEntry,
                [
                    uint(MKV.trackNumber, 1), uint(0x73C5, 101), uint(MKV.trackType, 1), string(MKV.codecID, "V_MPEG4/ISO/AVC"),
                    element(MKV.codecPrivate, s.avcC),
                    master(MKV.video, [uint(MKV.pixelWidth, UInt64(s.width)), uint(MKV.pixelHeight, UInt64(s.height))]),
                ]),
            master(
                MKV.trackEntry,
                [
                    uint(MKV.trackNumber, 2), uint(0x73C5, 102), uint(MKV.trackType, 2), string(MKV.codecID, s.audioCodec),
                    element(MKV.codecPrivate, s.asc), string(MKV.language, "eng"),
                    master(MKV.audio, [float(MKV.samplingFrequency, s.rate), uint(MKV.channels, UInt64(s.channels))]),
                ] + (s.audioCodec == "A_AAC" ? [uint(MKV.defaultDuration, UInt64(1024 / s.rate * 1e9))] : [])),
        ]
        if s.audio.isEmpty { entries.removeLast() }
        if o.subtitles {
            entries.append(
                master(
                    MKV.trackEntry,
                    [uint(MKV.trackNumber, 3), uint(0x73C5, 103), uint(MKV.trackType, 0x11), string(MKV.codecID, "S_TEXT/UTF8")]))
        }
        let tracks = master(MKV.tracks, entries)
        let clusters = self.clusters(s, o).reduce(Data(), +)
        func seekHead(_ positions: [(UInt32, Int)]) -> Data {
            master(
                MKV.seekHead,
                positions.map { master(MKV.seek, [element(MKV.seekID, id($0.0)), uint(MKV.seekPosition, UInt64($0.1), fixed: true)]) })
        }
        // Fixed-width positions: the SeekHead's size is known before the offsets it points at.
        let headSize = seekHead([(MKV.info, 0), (MKV.tracks, 0)]).count
        let body =
            o.tracksLast
            ? seekHead([(MKV.info, headSize), (MKV.tracks, headSize + info.count + clusters.count)]) + info + clusters + tracks
            : seekHead([(MKV.info, headSize), (MKV.tracks, headSize + info.count)]) + info + tracks + clusters
        return header + (o.unknownSizes ? id(MKV.segment) + unknown + body : element(MKV.segment, body))
    }

    private enum Item {
        case video(Sample)
        case audio([Sample])
        case text(Double, String)
    }

    /// Interleaved by decode time, a cluster about every second. Key frames go in BlockGroups, and every
    /// fourth delta frame too (with a ReferenceBlock); audio is laced four packets to a block.
    static func clusters(_ s: Source, _ o: Options) -> [Data] {
        var items: [(dts: Double, item: Item)] = s.video.map { ($0.dts, .video($0)) }
        let lace = o.lacing == .none ? 1 : 4
        for i in stride(from: 0, to: s.audio.count, by: lace) {
            let group = Array(s.audio[i..<min(i + lace, s.audio.count)])
            items.append((group[0].pts, .audio(group)))
        }
        if o.subtitles { items += [(0.5, .text(0.5, "Hello")), (1.2, .text(1.2, "World"))] }
        items.sort { $0.dts < $1.dts }
        func ms(_ t: Double) -> Int64 { Int64((t * 1000).rounded()) }
        var clusters: [Data] = []
        var current = Data()
        var start: Int64?
        var delta = 0
        func close() {
            guard let start else { return }
            let payload = uint(MKV.timestamp, UInt64(start)) + current
            clusters.append(o.unknownSizes ? id(MKV.cluster) + unknown + payload : element(MKV.cluster, payload))
            current = Data()
        }
        for (dts, item) in items {
            if start == nil || ms(dts) - start! >= 1000 {
                close()
                start = max(0, ms(dts))
            }
            let base = start!
            switch item {
            case .video(let v):
                let payload = block(track: 1, relative: Int16(ms(v.pts) - base), key: v.key, frames: [v.data], lacing: .none)
                if v.key {
                    current += master(MKV.blockGroup, [element(MKV.block, payload), uint(MKV.blockDuration, 33)])
                } else if delta % 4 == 3 {
                    current += master(MKV.blockGroup, [element(MKV.block, payload), element(MKV.referenceBlock, Data([0xDF]))])
                } else {
                    current += element(MKV.simpleBlock, payload)
                }
                if !v.key { delta += 1 }
            case .audio(let group):
                current += element(
                    MKV.simpleBlock,
                    block(track: 2, relative: Int16(ms(group[0].pts) - base), key: true, frames: group.map(\.data), lacing: o.lacing))
            case .text(let t, let line):
                let payload = block(track: 3, relative: Int16(ms(t) - base), key: true, frames: [Data(line.utf8)], lacing: .none)
                current += master(MKV.blockGroup, [element(MKV.block, payload), uint(MKV.blockDuration, 500)])
            }
        }
        close()
        return clusters
    }
}
