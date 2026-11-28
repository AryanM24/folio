import AudioToolbox
import Foundation

/// Ogg Opus (RFC 7845) around the packets AudioToolbox's Opus encoder writes into CAF.
/// AudioToolbox encodes Opus but can't write the Ogg container, so Folio pages the packets
/// itself: an OpusHead page, an OpusTags page, then audio pages whose granule position is
/// the 48 kHz sample count so far, pre-skip included.
nonisolated enum OggOpus {
    /// Re-wraps an Opus-in-CAF file as `.opus`. `inputRate` is the source's sample rate, for the header.
    static func write(caf: URL, to url: URL, inputRate: Double) throws {
        var opened: AudioFileID?
        guard AudioFileOpenURL(caf as CFURL, .readPermission, 0, &opened) == noErr, let file = opened else {
            throw ConvertError(.internal, "Couldn't reopen the Opus packets.")
        }
        defer { AudioFileClose(file) }
        var format = AudioStreamBasicDescription()
        var table = AudioFilePacketTableInfo()
        var count: UInt64 = 0
        var maxPacket: UInt32 = 0
        try property(file, kAudioFilePropertyDataFormat, &format)
        try property(file, kAudioFilePropertyPacketTableInfo, &table)
        try property(file, kAudioFilePropertyAudioDataPacketCount, &count)
        try property(file, kAudioFilePropertyMaximumPacketSize, &maxPacket)
        guard format.mFormatID == kAudioFormatOpus, count > 0, format.mChannelsPerFrame <= 2 else {
            throw ConvertError(.internal, "The Opus encoder wrote something Folio can't page.")
        }

        FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var pages = Pages(serial: UInt32.random(in: 1...UInt32.max))
        let preSkip = UInt16(clamping: table.mPrimingFrames)
        try handle.write(
            contentsOf: pages.page(
                [head(channels: UInt8(format.mChannelsPerFrame), preSkip: preSkip, rate: inputRate)], granule: 0, flags: 0x02))
        try handle.write(contentsOf: pages.page([tags()], granule: 0))

        // The last page's granule trims the encoder's padding: priming plus the real samples.
        let end = Int64(table.mPrimingFrames) + table.mNumberValidFrames
        let batch = 256
        var buffer = [UInt8](repeating: 0, count: Int(max(maxPacket, 1)) * batch)
        var descriptions = [AudioStreamPacketDescription](repeating: AudioStreamPacketDescription(), count: batch)
        var pending: [Data] = []
        var segments = 0
        var granule: Int64 = 0
        var index: Int64 = 0
        while index < Int64(count) {
            var bytes = UInt32(buffer.count)
            var packets = UInt32(min(Int64(batch), Int64(count) - index))
            let status = AudioFileReadPacketData(file, false, &bytes, &descriptions, index, &packets, &buffer)
            guard status == noErr || status == kAudioFileEndOfFileError, packets > 0 else {
                throw ConvertError(.internal, "Couldn't read the Opus packets (\(status)).")
            }
            for d in descriptions.prefix(Int(packets)) {
                let start = Int(d.mStartOffset)
                let packet = Data(buffer[start..<(start + Int(d.mDataByteSize))])
                let laces = packet.count / 255 + 1
                if segments + laces > 255 {
                    try handle.write(contentsOf: pages.page(pending, granule: granule))
                    pending = []
                    segments = 0
                }
                pending.append(packet)
                segments += laces
                granule += Int64(d.mVariableFramesInPacket > 0 ? d.mVariableFramesInPacket : format.mFramesPerPacket)
            }
            index += Int64(packets)
        }
        try handle.write(contentsOf: pages.page(pending, granule: min(granule, end), flags: 0x04))
    }

    /// `OpusHead`: version 1, channel count, pre-skip, input rate, no gain, mapping family 0 (mono or stereo).
    static func head(channels: UInt8, preSkip: UInt16, rate: Double) -> Data {
        var d = Data("OpusHead".utf8)
        d.append(1)
        d.append(channels)
        d.appendLE(preSkip)
        d.appendLE(UInt32(rate))
        d.appendLE(UInt16(0))
        d.append(0)
        return d
    }

    static func tags() -> Data {
        var d = Data("OpusTags".utf8)
        let vendor = Data("Folio".utf8)
        d.appendLE(UInt32(vendor.count))
        d.append(vendor)
        d.appendLE(UInt32(0))
        return d
    }

    /// Ogg pages of one logical stream, numbered in order.
    struct Pages {
        let serial: UInt32
        var sequence: UInt32 = 0

        /// Whole packets only (each under 255 lacing values together); `flags` 2 starts the stream, 4 ends it.
        mutating func page(_ packets: [Data], granule: Int64, flags: UInt8 = 0) -> Data {
            var lacing: [UInt8] = []
            for packet in packets {
                lacing += Array(repeating: 255, count: packet.count / 255) + [UInt8(packet.count % 255)]
            }
            var d = Data("OggS".utf8)
            d.append(0)
            d.append(flags)
            d.appendLE(UInt64(bitPattern: granule))
            d.appendLE(serial)
            d.appendLE(sequence)
            d.appendLE(UInt32(0))  // CRC, filled in below
            d.append(UInt8(lacing.count))
            d.append(contentsOf: lacing)
            for packet in packets { d.append(packet) }
            let crc = OggOpus.crc(d)
            d.replaceSubrange(22..<26, with: withUnsafeBytes(of: crc.littleEndian) { Data($0) })
            sequence += 1
            return d
        }
    }

    /// Ogg's CRC-32: polynomial 0x04C11DB7, most significant bit first, no reflection, starting at 0.
    static func crc(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0
        for byte in data { crc = (crc << 8) ^ table[Int((crc >> 24) ^ UInt32(byte))] }
        return crc
    }

    private static let table: [UInt32] = (0..<256).map { i in
        var r = UInt32(i) << 24
        for _ in 0..<8 { r = r & 0x8000_0000 != 0 ? (r << 1) ^ 0x04C1_1DB7 : r << 1 }
        return r
    }

    private static func property<T>(_ file: AudioFileID, _ id: AudioFilePropertyID, _ value: inout T) throws {
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioFileGetProperty(file, id, &size, $0) }
        guard status == noErr else { throw ConvertError(.internal, "Couldn't read the Opus packet table (\(status)).") }
    }
}

extension Data {
    fileprivate mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
