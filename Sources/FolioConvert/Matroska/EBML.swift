import Foundation

/// Matroska element IDs Folio reads (RFC 9559), marker bits included. Everything else is skipped by its size.
nonisolated enum MKV {
    static let ebml: UInt32 = 0x1A45_DFA3
    static let docType: UInt32 = 0x4282
    static let segment: UInt32 = 0x1853_8067
    static let seekHead: UInt32 = 0x114D_9B74
    static let seek: UInt32 = 0x4DBB
    static let seekID: UInt32 = 0x53AB
    static let seekPosition: UInt32 = 0x53AC
    static let info: UInt32 = 0x1549_A966
    static let timestampScale: UInt32 = 0x2A_D7B1
    static let duration: UInt32 = 0x4489
    static let tracks: UInt32 = 0x1654_AE6B
    static let trackEntry: UInt32 = 0xAE
    static let trackNumber: UInt32 = 0xD7
    static let trackType: UInt32 = 0x83
    static let codecID: UInt32 = 0x86
    static let codecPrivate: UInt32 = 0x63A2
    static let defaultDuration: UInt32 = 0x23_E383
    static let codecDelay: UInt32 = 0x56AA
    static let name: UInt32 = 0x536E
    static let language: UInt32 = 0x22_B59C
    static let video: UInt32 = 0xE0
    static let pixelWidth: UInt32 = 0xB0
    static let pixelHeight: UInt32 = 0xBA
    static let displayWidth: UInt32 = 0x54B0
    static let displayHeight: UInt32 = 0x54BA
    static let colour: UInt32 = 0x55B0
    static let matrix: UInt32 = 0x55B1
    static let bitsPerChannel: UInt32 = 0x55B2
    static let chromaHorz: UInt32 = 0x55B3
    static let chromaVert: UInt32 = 0x55B4
    static let range: UInt32 = 0x55B9
    static let transfer: UInt32 = 0x55BA
    static let primaries: UInt32 = 0x55BB
    static let audio: UInt32 = 0xE1
    static let samplingFrequency: UInt32 = 0xB5
    static let channels: UInt32 = 0x9F
    static let bitDepth: UInt32 = 0x6264
    static let contentEncodings: UInt32 = 0x6D80
    static let contentEncoding: UInt32 = 0x6240
    static let contentCompression: UInt32 = 0x5034
    static let compAlgo: UInt32 = 0x4254
    static let compSettings: UInt32 = 0x4255
    static let contentEncryption: UInt32 = 0x5035
    static let cluster: UInt32 = 0x1F43_B675
    static let timestamp: UInt32 = 0xE7
    static let simpleBlock: UInt32 = 0xA3
    static let blockGroup: UInt32 = 0xA0
    static let block: UInt32 = 0xA1
    static let blockDuration: UInt32 = 0x9B
    static let referenceBlock: UInt32 = 0xFB
    static let discardPadding: UInt32 = 0x75A2
    /// Level-1 children of Segment (SeekHead, Info, Tracks, Cluster, Cues, Tags, Chapters, Attachments):
    /// meeting one ends an unknown-size Cluster.
    static let topLevel: Set<UInt32> = [seekHead, info, tracks, cluster, 0x1C53_BB6B, 0x1254_C367, 0x1043_A770, 0x1941_A469]
}

nonisolated enum EBML {
    static let truncated = ConvertError(
        .corruptInput, "This Matroska file is cut short.", hint: "It may still be downloading, or a copy was interrupted.")

    static func corrupt(_ what: String) -> ConvertError { ConvertError(.corruptInput, "This Matroska file is damaged: it \(what).") }

    /// A variable-length integer in memory: the leading zero bits of the first byte give its length (1 to 8 bytes).
    static func vint(_ data: Data, _ cursor: inout Int) throws -> (value: UInt64, length: Int) {
        guard cursor >= data.startIndex, cursor < data.endIndex else { throw corrupt("has a block that's too short") }
        let first = data[cursor]
        let length = first.leadingZeroBitCount + 1
        guard length <= 8, data.endIndex - cursor >= length else { throw corrupt("has a malformed number in a block") }
        var value = UInt64(first) & (0xFF >> UInt64(length))
        for i in 1..<length { value = value << 8 | UInt64(data[cursor + i]) }
        cursor += length
        return (value, length)
    }
}

/// One element header: where its payload starts and how long it is (nil for an "unknown" size).
nonisolated struct EBMLElement {
    let id: UInt32
    let size: UInt64?
    let start: UInt64
    var end: UInt64? { size.map { start + $0 } }
}

/// Reads EBML from a file 1 MiB at a time (or from memory, for tests), so a 2-hour film is streamed, never loaded.
/// Every read checks its bounds first, so a damaged size throws CORRUPT_INPUT instead of allocating or trapping.
nonisolated final class EBMLReader {
    static let chunk = 1 << 20
    let length: UInt64
    private(set) var position: UInt64 = 0
    private let fetch: (UInt64, Int) throws -> Data
    private let handle: FileHandle?
    private var buffer = Data()
    private var bufferStart: UInt64 = 0

    init(url: URL) throws {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) } catch {
            throw ConvertError(.notFound, "Couldn't open “\(url.lastPathComponent)”.", hint: error.localizedDescription)
        }
        self.handle = handle
        length = (try? handle.seekToEnd()) ?? 0
        fetch = { offset, count in
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: count) ?? Data()
        }
    }

    init(data: Data) {
        handle = nil
        length = UInt64(data.count)
        fetch = { offset, count in
            let lower = data.startIndex + Int(offset)
            return data.subdata(in: lower..<min(data.endIndex, lower + count))
        }
    }

    deinit { try? handle?.close() }

    var atEnd: Bool { position >= length }

    func seek(to offset: UInt64) throws {
        guard offset <= length else { throw EBML.truncated }
        position = offset
    }

    func skip(_ element: EBMLElement) throws {
        guard let end = element.end else { throw EBML.corrupt("has an element of unknown size where Folio can't skip one") }
        try seek(to: end)
    }

    func bytes(_ count: Int) throws -> Data {
        guard count >= 0, UInt64(count) <= length - position else { throw EBML.truncated }
        let end = position + UInt64(count)
        if position < bufferStart || end > bufferStart + UInt64(buffer.count) {
            if count > Self.chunk {
                let data = try read(position, count)
                position = end
                return data
            }
            buffer = try read(position, Int(min(UInt64(Self.chunk), length - position)))
            bufferStart = position
        }
        let lower = buffer.startIndex + Int(position - bufferStart)
        position = end
        return buffer.subdata(in: lower..<lower + count)
    }

    func byte() throws -> UInt8 {
        if position >= bufferStart, position < bufferStart + UInt64(buffer.count) {
            let value = buffer[buffer.startIndex + Int(position - bufferStart)]
            position += 1
            return value
        }
        return try bytes(1)[0]
    }

    private func read(_ offset: UInt64, _ count: Int) throws -> Data {
        let data: Data
        do { data = try fetch(offset, count) } catch {
            throw ConvertError(.corruptInput, "Couldn't read the Matroska file.", hint: error.localizedDescription)
        }
        guard data.count == count else { throw EBML.truncated }
        return data
    }

    /// Element ID: 1 to 4 bytes, marker bits kept, as the specification writes them.
    func id() throws -> UInt32 {
        let first = try byte()
        let length = first.leadingZeroBitCount + 1
        guard length <= 4 else { throw EBML.corrupt("has an invalid element ID") }
        var value = UInt32(first)
        for _ in 1..<length { value = value << 8 | UInt32(try byte()) }
        return value
    }

    func header() throws -> EBMLElement {
        let id = try id()
        let first = try byte()
        let length = first.leadingZeroBitCount + 1
        guard length <= 8 else { throw EBML.corrupt("has an invalid element size") }
        var value = UInt64(first) & (0xFF >> UInt64(length))
        for _ in 1..<length { value = value << 8 | UInt64(try byte()) }
        let unknown = value == (UInt64(1) << (7 * UInt64(length))) - 1
        return EBMLElement(id: id, size: unknown ? nil : value, start: position)
    }

    /// Calls body for each child of a sized master element, then leaves the reader just past the element.
    func children(of element: EBMLElement, _ body: (EBMLElement) throws -> Void) throws {
        guard let end = element.end else { throw EBML.corrupt("has a header element of unknown size") }
        guard end <= length else { throw EBML.truncated }
        try seek(to: element.start)
        while position < end {
            let child = try header()
            guard let childEnd = child.end, childEnd <= end else { throw EBML.corrupt("has an element that overruns its parent") }
            try body(child)
            try seek(to: childEnd)
        }
    }

    // MARK: Payloads

    func payload(_ element: EBMLElement, limit: UInt64 = 1 << 28) throws -> Data {
        guard let size = element.size, size <= limit else { throw EBML.corrupt("has an element too large to read") }
        try seek(to: element.start)
        return try bytes(Int(size))
    }

    func uint(_ element: EBMLElement) throws -> UInt64 {
        try payload(element, limit: 8).reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// A two's-complement signed integer of 0 to 8 bytes.
    func int(_ element: EBMLElement) throws -> Int64 {
        let bits = 64 - 8 * Int(element.size ?? 0)
        let raw = Int64(bitPattern: try uint(element))
        return bits >= 64 ? 0 : (raw << bits) >> bits
    }

    func float(_ element: EBMLElement) throws -> Double {
        let bits = try uint(element)
        switch element.size {
        case 0: return 0
        case 4: return Double(Float(bitPattern: UInt32(truncatingIfNeeded: bits)))
        case 8: return Double(bitPattern: bits)
        default: throw EBML.corrupt("has a malformed number")
        }
    }

    func string(_ element: EBMLElement) throws -> String {
        String(decoding: try payload(element, limit: 1 << 16).prefix(while: { $0 != 0 }), as: UTF8.self)
    }
}
