public import Foundation

/// A read-only Compound File Binary (OLE2, MS-CFB) reader: the container inside .xls, .msg, .ppt and .doc.
///
/// Version 3 (512-byte sectors) and 4 (4096-byte sectors), the FAT, the DIFAT, the mini stream and the directory.
/// Every chain is bounded by the sector count, so a damaged or hostile file can't loop forever.
public nonisolated struct CompoundFile: Sendable {
    public struct Entry: Sendable {
        public var name: String
        /// 1 storage, 2 stream, 5 root.
        public var type: UInt8
        var start: UInt32
        public var size: Int
    }

    public enum Failure: Error, LocalizedError {
        case notCompoundFile, corrupt(String)
        public var errorDescription: String? {
            switch self {
            case .notCompoundFile: "This isn't an OLE2 compound file."
            case .corrupt(let why): "The compound file is damaged: \(why)."
            }
        }
    }

    public static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
    static let endOfChain: UInt32 = 0xFFFF_FFFE

    let data: [UInt8]
    let sectorSize: Int
    let miniCutoff: Int
    let fat: [UInt32]
    let miniFAT: [UInt32]
    let miniStream: [UInt8]
    public let entries: [Entry]

    public static func isCompoundFile(_ data: Data) -> Bool { data.prefix(8).elementsEqual(signature) }

    public init(_ data: Data) throws(Failure) {
        let bytes = [UInt8](data)
        guard bytes.count >= 512, bytes.prefix(8).elementsEqual(Self.signature) else { throw .notCompoundFile }
        let shift = Int(Self.u16(bytes, 0x1E))
        guard shift == 9 || shift == 12, Self.u16(bytes, 0x20) == 6 else { throw .corrupt("unexpected sector size") }
        let size = 1 << shift
        let sectorCount = bytes.count / size

        // The DIFAT: 109 FAT sector numbers in the header, then a chain of DIFAT sectors.
        var fatSectors = (0..<109).map { Self.u32(bytes, 0x4C + $0 * 4) }
        var difat = Self.u32(bytes, 0x44)
        var hops = 0
        while difat < 0xFFFF_FFFA, hops < sectorCount {
            let base = (Int(difat) + 1) * size
            guard base + size <= bytes.count else { throw .corrupt("a DIFAT sector is past the end") }
            let perSector = size / 4 - 1
            fatSectors += (0..<perSector).map { Self.u32(bytes, base + $0 * 4) }
            difat = Self.u32(bytes, base + perSector * 4)
            hops += 1
        }
        var fat: [UInt32] = []
        for sector in fatSectors where sector < 0xFFFF_FFFA {
            let base = (Int(sector) + 1) * size
            guard base + size <= bytes.count else { throw .corrupt("a FAT sector is past the end") }
            fat += (0..<size / 4).map { Self.u32(bytes, base + $0 * 4) }
        }

        // The directory, then the mini FAT and the mini stream (held by the root entry).
        let directory = try Self.chain(bytes, fat: fat, sectorSize: size, start: Self.u32(bytes, 0x30), length: nil)
        var entries: [Entry] = []
        for offset in stride(from: 0, to: directory.count - 127, by: 128) {
            let nameLength = min(64, Int(Self.u16(directory, offset + 64)))
            guard nameLength >= 2 else { continue }
            let units = (0..<(nameLength / 2 - 1)).map { Self.u16(directory, offset + $0 * 2) }
            var length = Int(Self.u32(directory, offset + 120))
            if size == 4096 { length |= Int(Self.u32(directory, offset + 124)) << 32 }
            entries.append(
                Entry(
                    name: String(decoding: units, as: UTF16.self), type: directory[offset + 66],
                    start: Self.u32(directory, offset + 116), size: length))
        }
        guard let root = entries.first, root.type == 5 else { throw .corrupt("there's no root entry") }
        let miniFATBytes = try Self.chain(bytes, fat: fat, sectorSize: size, start: Self.u32(bytes, 0x3C), length: nil)
        self.data = bytes
        self.sectorSize = size
        self.fat = fat
        self.entries = entries
        miniCutoff = Int(Self.u32(bytes, 0x38))
        miniFAT = (0..<miniFATBytes.count / 4).map { Self.u32(miniFATBytes, $0 * 4) }
        miniStream =
            root.start < 0xFFFF_FFFA ? try Self.chain(bytes, fat: fat, sectorSize: size, start: root.start, length: root.size) : []
    }

    /// The bytes of the first stream named `name` (case-insensitive, as MS-CFB compares names).
    public func stream(named name: String) throws(Failure) -> [UInt8]? {
        guard let entry = entries.first(where: { $0.type == 2 && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            return nil
        }
        if entry.size < miniCutoff {
            return try Self.chain(miniStream, fat: miniFAT, sectorSize: 64, start: entry.start, length: entry.size, base: 0)
        }
        return try Self.chain(data, fat: fat, sectorSize: sectorSize, start: entry.start, length: entry.size)
    }

    /// Follows a sector chain. Regular sectors start one sector in (after the header); mini sectors at 0.
    static func chain(
        _ bytes: [UInt8], fat: [UInt32], sectorSize: Int, start: UInt32, length: Int?, base: Int = 1
    ) throws(Failure) -> [UInt8] {
        var out: [UInt8] = []
        var sector = start
        var steps = 0
        while sector != endOfChain, sector < 0xFFFF_FFFA {
            guard Int(sector) < fat.count, steps <= fat.count else { throw .corrupt("a sector chain is broken") }
            let offset = (Int(sector) + base) * sectorSize
            guard offset < bytes.count else { throw .corrupt("a sector is past the end") }
            out += bytes[offset..<min(offset + sectorSize, bytes.count)]  // the last sector of a file is often cut short
            if let length, out.count >= length { break }
            sector = fat[Int(sector)]
            steps += 1
        }
        guard let length else { return out }
        guard out.count >= length else { throw .corrupt("a stream is shorter than its directory entry says") }
        return Array(out.prefix(length))
    }

    static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { i + 1 < b.count ? UInt16(b[i]) | UInt16(b[i + 1]) << 8 : 0 }
    static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        i + 3 < b.count ? UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 : 0
    }
}
