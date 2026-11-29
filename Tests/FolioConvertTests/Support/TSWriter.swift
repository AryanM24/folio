import AVFoundation  // not Foundation: this target also builds files that import Testing

/// A test-only MPEG-TS muxer: PAT, PMT and one PES per frame, for H.264 (Annex B, SPS/PPS before each
/// key frame) and AAC (ADTS), from the samples `EBMLWriter.read` takes out of an AVAssetWriter movie.
enum TSWriter {
    static let pmtPID = 0x1000, videoPID = 0x100, audioPID = 0x101
    /// Clock offset, as real streams start a little after zero.
    static let start = 0.2

    static func ts(_ s: EBMLWriter.Source) -> Data {
        var counters: [Int: UInt8] = [:]
        var out = Data()
        func emit(_ pid: Int, _ payload: Data, pcr: UInt64? = nil) { out += packets(pid, payload, pcr: pcr, counters: &counters) }
        let tables = {
            emit(0, psi(pat())); emit(pmtPID, psi(pmt(audio: !s.audio.isEmpty)))
        }

        let (sps, pps) = parameterSets(s.avcC)
        var items: [(dts: Double, video: Bool, sample: EBMLWriter.Sample)] = s.video.map { ($0.dts, true, $0) }
        items += s.audio.map { ($0.pts, false, $0) }
        items.sort { $0.dts < $1.dts }
        for item in items {
            let sample = item.sample
            if item.video {
                if sample.key { tables() }
                var es = Data([0, 0, 0, 1, 0x09, 0xF0])  // access unit delimiter
                if sample.key { es += (sps + pps).reduce(Data()) { $0 + Data([0, 0, 0, 1]) + $1 } }
                es += annexB(sample.data)
                let dts = clock(sample.dts)
                emit(videoPID, pes(0xE0, es, pts: clock(sample.pts), dts: dts), pcr: dts)
            } else {
                emit(audioPID, pes(0xC0, adts(s.asc, sample.data), pts: clock(sample.pts), dts: nil))
            }
        }
        return out
    }

    static func clock(_ seconds: Double) -> UInt64 { UInt64(((seconds + start) * 90_000).rounded()) }

    /// avcC → its SPS and PPS NAL units.
    static func parameterSets(_ avcC: Data) -> ([Data], [Data]) {
        let b = [UInt8](avcC)
        var i = 6
        func units(_ n: Int) -> [Data] {
            (0..<n).map { _ in
                let length = Int(b[i]) << 8 | Int(b[i + 1])
                defer { i += 2 + length }
                return Data(b[(i + 2)..<(i + 2 + length)])
            }
        }
        let sps = units(Int(b[5] & 0x1F))
        let count = Int(b[i])
        i += 1
        return (sps, units(count))
    }

    /// 4-byte length-prefixed NAL units → start codes.
    static func annexB(_ avcc: Data) -> Data {
        let b = [UInt8](avcc)
        var out = Data()
        var i = 0
        while i + 4 <= b.count {
            let length = b[i..<(i + 4)].reduce(0) { $0 << 8 | Int($1) }
            out += Data([0, 0, 0, 1]) + Data(b[(i + 4)..<min(b.count, i + 4 + length)])
            i += 4 + length
        }
        return out
    }

    /// A 7-byte ADTS header (no CRC) from the AudioSpecificConfig, then the packet.
    static func adts(_ asc: Data, _ packet: Data) -> Data {
        let a = [UInt8](asc)
        let profile = Int(a[0] >> 3) - 1, frequency = Int(a[0] & 7) << 1 | Int(a[1] >> 7), channels = Int(a[1] >> 3) & 0xF
        let length = 7 + packet.count
        return Data([
            0xFF, 0xF1, UInt8(profile << 6 | frequency << 2 | channels >> 2), UInt8((channels & 3) << 6 | length >> 11),
            UInt8(length >> 3 & 0xFF), UInt8((length & 7) << 5 | 0x1F), 0xFC,
        ]) + packet
    }

    static func timestamp(_ prefix: UInt8, _ t: UInt64) -> [UInt8] {
        [
            prefix << 4 | UInt8(t >> 29 & 0x0E) | 1, UInt8(t >> 22 & 0xFF), UInt8(t >> 14 & 0xFE) | 1, UInt8(t >> 7 & 0xFF),
            UInt8(t << 1 & 0xFE) | 1,
        ]
    }

    static func pes(_ stream: UInt8, _ es: Data, pts: UInt64, dts: UInt64?) -> Data {
        let fields = dts.map { timestamp(3, pts) + timestamp(1, $0) } ?? timestamp(2, pts)
        let header: [UInt8] = [0x80, dts == nil ? 0x80 : 0xC0, UInt8(fields.count)] + fields
        let length = header.count + es.count
        // Video may leave the length at 0 (unbounded); audio packets always fit.
        let field = stream == 0xE0 || length > 0xFFFF ? 0 : length
        return Data([0, 0, 1, stream, UInt8(field >> 8), UInt8(field & 0xFF)] + header) + es
    }

    /// 188-byte packets; the last one is padded with adaptation-field stuffing.
    static func packets(_ pid: Int, _ payload: Data, pcr: UInt64?, counters: inout [Int: UInt8]) -> Data {
        var out = Data()
        var rest = payload[...]
        var first = true
        while first || !rest.isEmpty {
            var adaptation: [UInt8] = []
            if first, let pcr {
                adaptation = [
                    0x10, UInt8(pcr >> 25 & 0xFF), UInt8(pcr >> 17 & 0xFF), UInt8(pcr >> 9 & 0xFF), UInt8(pcr >> 1 & 0xFF),
                    UInt8((pcr & 1) << 7) | 0x7E, 0,
                ]
            }
            var room = 184 - (adaptation.isEmpty ? 0 : 1 + adaptation.count)
            if rest.count < room {
                // Stuff: the adaptation field grows until the payload fills the packet exactly.
                let length = 183 - rest.count
                if length > 0, adaptation.isEmpty { adaptation = [0] }
                adaptation += [UInt8](repeating: 0xFF, count: max(0, length - adaptation.count))
                room = rest.count
            }
            let counter = counters[pid, default: 0]
            counters[pid] = (counter + 1) & 0xF
            let control: UInt8 = adaptation.isEmpty && room == 184 ? 0x10 : 0x30
            var packet: [UInt8] = [0x47, (first ? 0x40 : 0) | UInt8(pid >> 8), UInt8(pid & 0xFF), control | counter]
            if control == 0x30 { packet += [UInt8(adaptation.count)] + adaptation }
            packet += rest.prefix(room)
            rest = rest.dropFirst(room)
            out += Data(packet)
            first = false
        }
        return out
    }

    /// A PSI section in one packet's payload: pointer field, section, 0xFF fill.
    static func psi(_ section: [UInt8]) -> Data {
        let body = [0] + section + crc(section)
        return Data(body + [UInt8](repeating: 0xFF, count: 184 - body.count))
    }

    static func pat() -> [UInt8] {
        [0x00, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, UInt8(0xE0 | pmtPID >> 8), UInt8(pmtPID & 0xFF)]
    }

    static func pmt(audio: Bool) -> [UInt8] {
        var streams: [UInt8] = [0x1B, UInt8(0xE0 | videoPID >> 8), UInt8(videoPID & 0xFF), 0xF0, 0]
        if audio { streams += [0x0F, UInt8(0xE0 | audioPID >> 8), UInt8(audioPID & 0xFF), 0xF0, 0] }
        let length = 9 + streams.count + 4
        return [0x02, 0xB0, UInt8(length), 0, 1, 0xC1, 0, 0, UInt8(0xE0 | videoPID >> 8), UInt8(videoPID & 0xFF), 0xF0, 0] + streams
    }

    /// CRC-32/MPEG-2: polynomial 0x04C11DB7, no reflection, no final xor.
    static func crc(_ bytes: [UInt8]) -> [UInt8] {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte) << 24
            for _ in 0..<8 { crc = crc & 0x8000_0000 != 0 ? crc << 1 ^ 0x04C1_1DB7 : crc << 1 }
        }
        return [UInt8(crc >> 24), UInt8(crc >> 16 & 0xFF), UInt8(crc >> 8 & 0xFF), UInt8(crc & 0xFF)]
    }
}
