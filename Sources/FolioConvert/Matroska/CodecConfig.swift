import AudioToolbox
import CoreMedia
import CoreVideo
import Foundation

/// Matroska CodecID + CodecPrivate → the CoreMedia format descriptions AVAssetWriter passes through.
///
/// Magic cookies follow what CoreAudio itself writes (probed on macOS 27): an MPEG-4 ES_Descriptor for AAC,
/// the OpusHead packet for Opus, the Xiph-laced headers for Vorbis, a whole dfLa box for FLAC, and none for AC-3 and MP3.
nonisolated enum CodecConfig {
    /// Short names, the same words VideoConverter.inspect uses.
    static func name(_ codecID: String) -> String {
        switch codecID {
        case "V_MPEG4/ISO/AVC": "h264"
        case "V_MPEGH/ISO/HEVC": "hevc"
        case "V_AV1": "av1"
        case "V_VP9": "vp9"
        case "V_VP8": "vp8"
        case "A_OPUS": "opus"
        case "A_FLAC": "flac"
        case "A_AC3": "ac3"
        case "A_EAC3": "eac3"
        case "A_VORBIS": "vorbis"
        case "A_MPEG/L3": "mp3"
        case "S_TEXT/UTF8": "srt"
        case "S_TEXT/WEBVTT": "webvtt"
        case "S_TEXT/ASS", "S_TEXT/SSA": "ass"
        case "S_HDMV/PGS": "pgs"
        case "S_VOBSUB": "vobsub"
        default: codecID.hasPrefix("A_AAC") ? "aac" : codecID.lowercased()
        }
    }

    /// AudioToolbox's Vorbis format ID, 'vorb'.
    static let vorbis: AudioFormatID = 0x766F_7262

    /// nil when the track can't be passed through: VP8, PCM, damaged configs, compressed or encrypted frames.
    static func description(_ t: MatroskaTrack) -> CMFormatDescription? {
        guard !t.undecodable else { return nil }
        let p = [UInt8](t.codecPrivate)
        switch t.codecID {
        case "V_MPEG4/ISO/AVC":
            guard p.count >= 7, p[0] == 1 else { return nil }
            return video(kCMVideoCodecType_H264, "avcC", t.codecPrivate, t)
        case "V_MPEGH/ISO/HEVC":
            guard p.count >= 23, p[0] == 1 else { return nil }
            return video(kCMVideoCodecType_HEVC, "hvcC", t.codecPrivate, t)
        case "V_AV1":
            guard p.count >= 4, p[0] == 0x81 else { return nil }
            return video(kCMVideoCodecType_AV1, "av1C", t.codecPrivate, t)
        case "V_VP9":
            return video(kCMVideoCodecType_VP9, "vpcC", vpcC(t), t)
        case "A_OPUS":
            guard p.count >= 19, p[0..<8] == [0x4F, 0x70, 0x75, 0x73, 0x48, 0x65, 0x61, 0x64] else { return nil }
            return audio(kAudioFormatOpus, rate: 48_000, channels: Int(p[9]), frames: 960, cookie: t.codecPrivate)
        case "A_FLAC":
            guard let cookie = dfLa(t.codecPrivate) else { return nil }
            let s = [UInt8](cookie[16...])  // STREAMINFO
            let rate = Int(s[10]) << 12 | Int(s[11]) << 4 | Int(s[12]) >> 4
            let channels = Int(s[12] >> 1 & 7) + 1
            let bits = (Int(s[12] & 1) << 4 | Int(s[13] >> 4)) + 1
            let flags: AudioFormatFlags = [16: 1, 20: 2, 24: 3, 32: 4][bits] ?? 0
            let frames = UInt32(s[2]) << 8 | UInt32(s[3])
            return audio(kAudioFormatFLAC, rate: Double(rate), channels: channels, frames: frames, flags: flags, cookie: cookie)
        case "A_VORBIS":
            // AudioToolbox decodes Vorbis ('vorb', no SDK constant) and takes Matroska's CodecPrivate (the three
            // Xiph-laced header packets) as its magic cookie: probed on macOS 27, the same bytes Ogg's reader hands it.
            guard p.count >= 3, p[0] == 2 else { return nil }
            return audio(vorbis, rate: t.sampleRate, channels: t.channels, frames: 0, cookie: t.codecPrivate)
        case "A_AC3": return audio(kAudioFormatAC3, rate: t.sampleRate, channels: t.channels, frames: 1536, cookie: nil)
        case "A_EAC3": return audio(kAudioFormatEnhancedAC3, rate: t.sampleRate, channels: t.channels, frames: 1536, cookie: nil)
        case "A_MPEG/L3": return audio(kAudioFormatMPEGLayer3, rate: t.sampleRate, channels: t.channels, frames: 1152, cookie: nil)
        case let id where id.hasPrefix("A_AAC"):
            guard let asc = p.count >= 2 ? t.codecPrivate : audioSpecificConfig(t) else { return nil }
            return audio(kAudioFormatMPEG4AAC, rate: t.sampleRate, channels: t.channels, frames: 1024, cookie: esds(asc))
        default: return nil
        }
    }

    static func video(_ codec: CMVideoCodecType, _ atom: String, _ config: Data, _ t: MatroskaTrack) -> CMFormatDescription? {
        guard t.width > 0, t.height > 0 else { return nil }
        var extensions: [CFString: Any] = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: [atom: config]]
        // Colour code points (ITU-T H.273) carry over, so HDR stays HDR in the MOV/MP4.
        if let p = t.primaries, let value = CVColorPrimariesGetStringForIntegerCodePoint(Int32(clamping: p)) {
            extensions[kCMFormatDescriptionExtension_ColorPrimaries] = value.takeUnretainedValue()
        }
        if let p = t.transfer, let value = CVTransferFunctionGetStringForIntegerCodePoint(Int32(clamping: p)) {
            extensions[kCMFormatDescriptionExtension_TransferFunction] = value.takeUnretainedValue()
        }
        if let p = t.matrix, let value = CVYCbCrMatrixGetStringForIntegerCodePoint(Int32(clamping: p)) {
            extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = value.takeUnretainedValue()
        }
        if t.range == 2 { extensions[kCMFormatDescriptionExtension_FullRangeVideo] = true }
        if let (h, v) = pixelAspect(t) {
            extensions[kCMFormatDescriptionExtension_PixelAspectRatio] = [
                kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: h, kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: v,
            ]
        }
        var out: CMFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: nil, codecType: codec, width: Int32(clamping: t.width), height: Int32(clamping: t.height),
            extensions: extensions as CFDictionary, formatDescriptionOut: &out)
        return status == noErr ? out : nil
    }

    /// The pixel shape DisplayWidth × DisplayHeight implies for the stored picture, in lowest terms; nil for square pixels.
    /// The ratio holds whatever DisplayUnit says (pixels, centimetres, inches or an aspect ratio).
    /// Sizes come straight from the file, so anything outside 1...65535 is ignored rather than multiplied.
    static func pixelAspect(_ t: MatroskaTrack) -> (Int, Int)? {
        let sizes = 1...65535
        guard [t.displayWidth, t.displayHeight, t.width, t.height].allSatisfy(sizes.contains) else { return nil }
        // Each product is below 2^32, so UInt64 can't overflow.
        let h = UInt64(t.displayWidth) * UInt64(t.height), v = UInt64(t.displayHeight) * UInt64(t.width)
        guard h != v else { return nil }
        var (a, b) = (h, v)
        while b != 0 { (a, b) = (b, a % b) }
        guard let x = Int32(exactly: h / a), let y = Int32(exactly: v / a) else { return nil }
        return (Int(x), Int(y))
    }

    static func audio(
        _ format: AudioFormatID, rate: Double, channels: Int, frames: UInt32, flags: AudioFormatFlags = 0, cookie: Data?
    ) -> CMFormatDescription? {
        guard rate >= 1000, rate <= 768_000, (1...32).contains(channels) else { return nil }
        var asbd = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: format, mFormatFlags: flags, mBytesPerPacket: 0, mFramesPerPacket: frames, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        var out: CMAudioFormatDescription?
        let status = (cookie ?? Data()).withUnsafeBytes { bytes in
            CMAudioFormatDescriptionCreate(
                allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: bytes.count,
                magicCookie: bytes.count > 0 ? bytes.baseAddress : nil, extensions: nil, formatDescriptionOut: &out)
        }
        return status == noErr ? out : nil
    }

    /// VP9's vpcC box (VP Codec ISO Media File Format, version 1). Matroska's CodecPrivate only carries optional
    /// profile, level, bit-depth and chroma features, so the rest comes from the Colour element.
    static func vpcC(_ t: MatroskaTrack) -> Data {
        var features: [UInt8: Int] = [:]
        let b = [UInt8](t.codecPrivate)
        var i = 0
        while i + 2 <= b.count {
            let length = Int(b[i + 1])
            if length == 1, i + 2 < b.count { features[b[i]] = Int(b[i + 2]) }
            i += 2 + length
        }
        let depth = features[3] ?? t.bitDepth ?? 8
        // vpcC chroma: 0 and 1 are 4:2:0 (left or top-left siting), 2 is 4:2:2, 3 is 4:4:4.
        let chroma: Int
        if let value = features[4] {
            chroma = value
        } else if t.chromaHorz == 0, t.chromaVert == 0 {
            chroma = 3
        } else if t.chromaHorz == 1, t.chromaVert == 0 {
            chroma = 2
        } else {
            chroma = 0
        }
        let profile = features[1] ?? (depth > 8 ? 2 : 0) + (chroma >= 2 ? 1 : 0)
        let level = features[2] ?? vp9Level(pixels: t.width * t.height)
        let full = t.range == 2 ? 1 : 0
        let byte = { (value: Int) in UInt8(clamping: value) }
        return Data([
            1, 0, 0, 0, byte(profile), byte(level), byte((depth & 0xF) << 4 | (chroma & 7) << 1 | full),
            byte(t.primaries ?? 2), byte(t.transfer ?? 2), byte(t.matrix ?? 2), 0, 0,
        ])
    }

    /// The smallest VP9 level whose picture size fits (levels 1 to 6.2 as 10 to 62).
    static func vp9Level(pixels: Int) -> Int {
        let levels = [
            (36_864, 10), (73_728, 11), (122_880, 20), (245_760, 21), (552_960, 30), (983_040, 31), (2_228_224, 40), (8_912_896, 50),
        ]
        return levels.first { pixels <= $0.0 }?.1 ?? 60
    }

    /// An MPEG-4 ES_Descriptor around an AudioSpecificConfig: the magic cookie CoreAudio uses for AAC.
    static func esds(_ asc: Data) -> Data {
        func descriptor(_ tag: UInt8, _ body: Data) -> Data {
            let n = body.count
            let size = [UInt8(0x80 | (n >> 21) & 0x7F), UInt8(0x80 | (n >> 14) & 0x7F), UInt8(0x80 | (n >> 7) & 0x7F), UInt8(n & 0x7F)]
            return Data([tag] + size) + body
        }
        // Object type 0x40 (MPEG-4 audio), stream type 0x15 (audio); buffer size and bitrates unknown (0).
        let config = descriptor(0x04, Data([0x40, 0x15] + [UInt8](repeating: 0, count: 11)) + descriptor(0x05, asc))
        return descriptor(0x03, Data([0, 0, 0]) + config + descriptor(0x06, Data([0x02])))
    }

    /// Older muxers name the AAC profile in the CodecID (A_AAC/MPEG4/LC) and leave CodecPrivate empty.
    static func audioSpecificConfig(_ t: MatroskaTrack) -> Data? {
        let rates: [Double] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        guard let index = rates.firstIndex(of: t.sampleRate), (1...7).contains(t.channels) else { return nil }
        // shortcut: SBR/PS flavours are described by their AAC-LC core; signal SBR explicitly if HE-AAC output matters.
        let object = t.codecID.hasSuffix("/MAIN") ? 1 : 2
        let bits = object << 11 | index << 7 | t.channels << 3
        return Data([UInt8(bits >> 8), UInt8(bits & 0xFF)])
    }

    /// FLAC's dfLa box (just the STREAMINFO block), from Matroska's "fLaC" + metadata blocks.
    static func dfLa(_ codecPrivate: Data) -> Data? {
        let b = [UInt8](codecPrivate)
        guard b.count >= 42, b[0..<4] == [0x66, 0x4C, 0x61, 0x43], b[4] & 0x7F == 0, b[5..<8] == [0, 0, 34] else { return nil }
        let body: [UInt8] = [0, 0, 0, 0, 0x80, 0, 0, 34] + b[8..<42]
        return Data([0, 0, 0, UInt8(8 + body.count)] + Array("dfLa".utf8) + body)
    }

    /// Samples at 48 kHz in one Opus packet, from its TOC byte (RFC 6716, section 3.1).
    static func opusSamples(_ packet: Data) -> Int? {
        guard let toc = packet.first else { return nil }
        let config = Int(toc >> 3)
        let per =
            switch config {
            case 0...11: [480, 960, 1920, 2880][config % 4]
            case 12...15: [480, 960][config % 2]
            default: [120, 240, 480, 960][config % 4]
            }
        switch toc & 3 {
        case 0: return per
        case 1, 2: return per * 2
        default:
            guard packet.count >= 2 else { return nil }
            return per * Int(packet[packet.startIndex + 1] & 0x3F)
        }
    }
}
