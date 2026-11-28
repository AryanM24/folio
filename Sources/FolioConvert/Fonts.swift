import Compression
import CoreText
public import Foundation
import zlib

/// Font conversions (ttf, otf, ttc, woff, woff2), built on CoreText and the Compression framework.
///
/// Folio reads sfnt (TrueType and OpenType), collections and WOFF itself; WOFF2 is decoded by CoreText, whose
/// `CTFontCopyTable` hands back the reconstructed tables. Writing re-packs those tables: an sfnt with fresh
/// checksums, WOFF with zlib per table, or WOFF2 with Brotli and the null glyf/loca transform (valid WOFF2, larger
/// than Google's encoder makes). A collection becomes a folder with one font per face.
public nonisolated enum FontConverter: FamilyConverter {
    public static let family: Format.Family = .font

    /// Largest table or font Folio will inflate, so a crafted WOFF can't exhaust memory.
    static let maxBytes = 256 << 20
    /// Faces in a collection share tables, so the bytes written can far exceed the file: this caps the sum.
    static let maxCollectionBytes = 1 << 30

    public static func targets(from source: Format) -> [Target] {
        let candidates: [Format] =
            switch source {
            case .ttf, .otf: [.woff, .woff2]
            case .ttc: [.ttf, .otf, .woff, .woff2]
            case .woff: [.ttf, .otf, .woff2]
            case .woff2: [.ttf, .otf, .woff]
            default: []
            }
        return candidates.map { to in
            Target(
                to: to, fidelity: .lossless, losslessAvailable: true,
                notes: source == .ttc
                    ? "One file per face, in a folder."
                    : to == .woff2 ? "Brotli without glyph transforms: valid, a little larger than a web font service makes." : nil)
        }
    }

    public static func convert(_ job: Job) async throws -> Outcome {
        try await offPool { try convertNow(job) }
    }

    static func convertNow(_ job: Job) throws -> Outcome {
        let faces = try read(job.input, as: job.source)
        guard !faces.isEmpty else { throw ConvertError(.corruptInput, "\(job.input.lastPathComponent) has no fonts in it.") }
        var warnings: [String] = []
        let isDirectory = faces.count > 1
        if isDirectory { try FileManager.default.createDirectory(at: job.output, withIntermediateDirectories: false) }
        var glyphs: [Int] = []
        var used: Set<String> = []
        for (i, face) in faces.enumerated() {
            let data: Data =
                switch job.target {
                case .ttf, .otf: sfnt(face)
                case .woff: try woff(face)
                case .woff2: try woff2(face)
                default: throw ConvertError(.unsupportedPair, "Folio can't write fonts as \(job.target.title).")
                }
            let cff = face.tables["CFF "] != nil || face.tables["CFF2"] != nil
            if job.target == .ttf, cff { warnings.append("This font has PostScript (CFF) outlines; .otf is the usual extension for it.") }
            if job.target == .otf, !cff, face.tables["glyf"] != nil {
                warnings.append("This font has TrueType outlines; .ttf is the usual extension for it.")
            }
            let url =
                isDirectory
                ? job.output.appending(path: "\(uniqueName(fileName(face, index: i), used: &used)).\(job.target.fileExtension)")
                : job.output
            try data.write(to: url, options: .withoutOverwriting)
            // Counted now rather than keeping every output in memory until the end.
            if job.verify { glyphs.append(loadedGlyphCount(data)) }
        }
        var outcome = Outcome(
            fidelity: .lossless, method: "repack",
            details: ["faces": .int(Int64(faces.count)), "tables": .int(Int64(faces[0].tables.count))],
            warnings: Array(Set(warnings)).sorted(), isDirectory: isDirectory)
        if job.verify {
            // CoreText must load every output with the source's glyph count.
            let expected = faces.map { $0.glyphCount }
            let actual = glyphs
            outcome.verification = Verification(
                passed: expected == actual, checks: ["opens in CoreText", expected == actual ? "same glyph count" : "glyph count differs"],
                metrics: ["glyphs": Double(actual.first ?? 0)])
        }
        return outcome
    }

    public static func inspect(_ url: URL, format: Format) async throws -> [String: JSONValue] {
        try await offPool {
            guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
                let first = descriptors.first
            else { throw ConvertError(.corruptInput, "CoreText can't read \(url.lastPathComponent) as a font.") }
            let font = CTFontCreateWithFontDescriptor(first, 12, nil)
            func name(_ key: CFString) -> JSONValue? { (CTFontCopyName(font, key) as String?).map(JSONValue.string) }
            var meta: [String: JSONValue] = [
                "faces": .int(Int64(descriptors.count)), "glyphs": .int(Int64(CTFontGetGlyphCount(font))),
                "tables": .int(Int64(tableTags(font).count)),
            ]
            meta["family"] = name(kCTFontFamilyNameKey)
            meta["style"] = name(kCTFontStyleNameKey)
            meta["full_name"] = name(kCTFontFullNameKey)
            meta["postscript_name"] = name(kCTFontPostScriptNameKey)
            meta["version"] = name(kCTFontVersionNameKey)
            meta["license"] = name(kCTFontLicenseNameKey)
            meta["copyright"] = name(kCTFontCopyrightNameKey)
            meta["outlines"] = .string(CTFontCopyTable(font, CTFontTableTag(0x4346_4620), []) != nil ? "PostScript (CFF)" : "TrueType")
            return meta
        }
    }

    // MARK: Model

    /// One font face: its sfnt version (flavor) and tables by tag.
    struct Face {
        var flavor: UInt32
        var tables: [String: Data]

        var glyphCount: Int {
            guard let maxp = tables["maxp"], maxp.count >= 6 else { return 0 }
            return Int(be16(maxp, 4))
        }
    }

    static func loadedGlyphCount(_ data: Data) -> Int {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor],
            let first = descriptors.first
        else { return -1 }
        return CTFontGetGlyphCount(CTFontCreateWithFontDescriptor(first, 12, nil))
    }

    /// `name`, or `name 2`, `name 3`… when an earlier face took it. Compared case-insensitively, like the disk.
    static func uniqueName(_ name: String, used: inout Set<String>) -> String {
        var candidate = name
        var n = 1
        while !used.insert(candidate.lowercased()).inserted {
            n += 1
            candidate = "\(name) \(n)"
        }
        return candidate
    }

    static func fileName(_ face: Face, index: Int) -> String {
        // The PostScript name (nameID 6) when the name table has a usable one.
        if let name = face.tables["name"], let ps = postScriptName(name), !ps.isEmpty { return ps }
        return "Face \(index + 1)"
    }

    static func postScriptName(_ table: Data) -> String? {
        guard table.count >= 6 else { return nil }
        let count = Int(be16(table, 2)), storage = Int(be16(table, 4))
        for i in 0..<count {
            let r = 6 + i * 12
            guard r + 12 <= table.count, be16(table, r + 6) == 6 else { continue }
            let platform = be16(table, r), length = Int(be16(table, r + 8)), offset = storage + Int(be16(table, r + 10))
            guard offset + length <= table.count else { continue }
            let bytes = table.subdata(in: offset..<offset + length)
            let s = platform == 1 ? String(decoding: bytes, as: UTF8.self) : String(data: bytes, encoding: .utf16BigEndian)
            if let s { return String(s.filter { $0.isLetter || $0.isNumber || "-_".contains($0) }.prefix(63)) }
        }
        return nil
    }

    // MARK: Reading

    static func read(_ url: URL, as format: Format) throws -> [Face] {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch {
            throw ConvertError(.notFound, "Couldn't read \(url.lastPathComponent).")
        }
        guard data.count >= 12 else { throw ConvertError(.corruptInput, "\(url.lastPathComponent) is too short to be a font.") }
        switch be32(data, 0) {
        case 0x7474_6366:  // 'ttcf'
            let count = Int(be32(data, 8))
            guard count > 0, count < 1000, 12 + count * 4 <= data.count else {
                throw ConvertError(.corruptInput, "This font collection is damaged.")
            }
            // Faces that point at the same table share one copy of it.
            var shared: [Range<Int>: Data] = [:]
            var total = 0
            return try (0..<count).map {
                let face = try sfntFace(data, at: Int(be32(data, 12 + $0 * 4)), shared: &shared)
                total += face.tables.values.reduce(0) { $0 + $1.count }
                guard total <= maxCollectionBytes else {
                    throw ConvertError(.tooLarge, "This font collection's faces add up to more than \(maxCollectionBytes >> 20) MB.")
                }
                return face
            }
        case 0x774F_4646: return [try woffFace(data)]  // 'wOFF'
        case 0x774F_4632: return try coreTextFaces(data)  // 'wOF2'
        default: return [try sfntFace(data, at: 0)]
        }
    }

    static func sfntFace(_ data: Data, at start: Int) throws -> Face {
        var shared: [Range<Int>: Data] = [:]
        return try sfntFace(data, at: start, shared: &shared)
    }

    static func sfntFace(_ data: Data, at start: Int, shared: inout [Range<Int>: Data]) throws -> Face {
        guard start >= 0, start + 12 <= data.count else { throw ConvertError(.corruptInput, "This font is damaged.") }
        let count = Int(be16(data, start + 4))
        // No tables would underflow the header's rangeShift when the font is written back.
        guard count > 0, start + 12 + count * 16 <= data.count else {
            throw ConvertError(.corruptInput, "This font's table directory is damaged.")
        }
        var tables: [String: Data] = [:]
        for i in 0..<count {
            let r = start + 12 + i * 16
            let offset = Int(be32(data, r + 8)), length = Int(be32(data, r + 12))
            guard offset + length <= data.count else { throw ConvertError(.corruptInput, "A table in this font runs past the end.") }
            let range = offset..<offset + length
            if shared[range] == nil { shared[range] = data.subdata(in: range) }
            tables[tag(be32(data, r))] = shared[range]
        }
        return Face(flavor: be32(data, start), tables: tables)
    }

    static func woffFace(_ data: Data) throws -> Face {
        guard data.count >= 44 else { throw ConvertError(.corruptInput, "This WOFF file is damaged.") }
        let count = Int(be16(data, 12))
        guard count > 0, 44 + count * 20 <= data.count else { throw ConvertError(.corruptInput, "This WOFF table directory is damaged.") }
        var tables: [String: Data] = [:]
        var total = 0
        for i in 0..<count {
            let r = 44 + i * 20
            let offset = Int(be32(data, r + 4)), compressed = Int(be32(data, r + 8)), original = Int(be32(data, r + 12))
            total += original
            guard offset + compressed <= data.count, original <= maxBytes, total <= maxBytes else {
                throw ConvertError(.corruptInput, "A table in this WOFF file is damaged or too large.")
            }
            let raw = data.subdata(in: offset..<offset + compressed)
            tables[tag(be32(data, r))] = compressed < original ? try inflate(raw, size: original) : raw
        }
        return Face(flavor: be32(data, 4), tables: tables)
    }

    /// WOFF2 through CoreText: every face it finds, with the tables it reconstructs.
    static func coreTextFaces(_ data: Data) throws -> [Face] {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor], !descriptors.isEmpty
        else {
            throw ConvertError(.corruptInput, "CoreText can't read this WOFF2 file.")
        }
        return descriptors.map { descriptor in
            let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
            var tables: [String: Data] = [:]
            for t in tableTags(font) {
                if let table = CTFontCopyTable(font, t, []) as Data? { tables[tag(t)] = table }
            }
            return Face(flavor: tables["CFF "] != nil || tables["CFF2"] != nil ? 0x4F54_544F : 0x0001_0000, tables: tables)
        }
    }

    /// The array CoreText returns holds the tags themselves, not objects, so it can't be bridged to Swift.
    static func tableTags(_ font: CTFont) -> [CTFontTableTag] {
        guard let array = CTFontCopyAvailableTables(font, []) else { return [] }
        return (0..<CFArrayGetCount(array)).map { CTFontTableTag(UInt(bitPattern: CFArrayGetValueAtIndex(array, $0))) }
    }

    static func inflate(_ data: Data, size: Int) throws -> Data {
        var out = Data(count: size)
        var length = uLongf(size)
        let status = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                uncompress(
                    dst.bindMemory(to: Bytef.self).baseAddress, &length, src.bindMemory(to: Bytef.self).baseAddress, uLong(data.count))
            }
        }
        guard status == Z_OK, Int(length) == size else { throw ConvertError(.corruptInput, "A compressed table in this font is damaged.") }
        return out
    }

    // MARK: Writing

    static func checksum(_ data: Data) -> UInt32 {
        var sum: UInt32 = 0
        var i = 0
        while i < data.count {
            var word: UInt32 = 0
            for k in 0..<4 { word = word << 8 | UInt32(i + k < data.count ? data[data.startIndex + i + k] : 0) }
            sum &+= word
            i += 4
        }
        return sum
    }

    static func padded(_ data: Data) -> Data { data + Data(count: (4 - data.count % 4) % 4) }

    /// A complete sfnt: tables sorted by tag, 4-byte aligned, checksums and head.checkSumAdjustment recomputed.
    static func sfnt(_ face: Face) -> Data {
        var tables = face.tables
        if var head = tables["head"], head.count >= 12 {
            head.replaceSubrange(8..<12, with: Data(count: 4))  // zeroed while summing, as the spec requires
            tables["head"] = head
        }
        let tags = tables.keys.sorted()
        let count = tags.count
        var entrySelector = 0
        while 1 << (entrySelector + 1) <= count { entrySelector += 1 }
        let searchRange = (1 << entrySelector) * 16
        var out = Data()
        out.append(be: face.flavor)
        out.append(be16: UInt16(count))
        out.append(be16: UInt16(searchRange))
        out.append(be16: UInt16(entrySelector))
        out.append(be16: UInt16(count * 16 - searchRange))
        var offset = 12 + count * 16
        var body = Data()
        for t in tags {
            let table = tables[t]!
            out.append(be: tagValue(t))
            out.append(be: checksum(table))
            out.append(be: UInt32(offset))
            out.append(be: UInt32(table.count))
            body.append(padded(table))
            offset += padded(table).count
        }
        out.append(body)
        if let headIndex = tags.firstIndex(of: "head"), tables["head"]!.count >= 12 {
            let headOffset = Int(be32(out, 12 + headIndex * 16 + 8))
            var adjustment = Data()
            adjustment.append(be: 0xB1B0_AFBA &- checksum(out))
            out.replaceSubrange((headOffset + 8)..<(headOffset + 12), with: adjustment)
        }
        return out
    }

    /// WOFF 1.0: the sfnt's tables, each zlib-compressed when that makes it smaller.
    static func woff(_ face: Face) throws -> Data {
        let font = sfnt(face)
        let final = try sfntFace(font, at: 0)
        let tags = final.tables.keys.sorted()
        var directory = Data(), body = Data()
        var offset = 44 + tags.count * 20
        for t in tags {
            let table = final.tables[t]!
            let compressed = try deflate(table)
            let stored = compressed.count < table.count ? compressed : table
            directory.append(be: tagValue(t))
            directory.append(be: UInt32(offset))
            directory.append(be: UInt32(stored.count))
            directory.append(be: UInt32(table.count))
            directory.append(be: checksum(table))
            body.append(padded(stored))
            offset += padded(stored).count
        }
        var out = Data()
        out.append(be: 0x774F_4646)
        out.append(be: face.flavor)
        out.append(be: UInt32(44 + directory.count + body.count))
        out.append(be16: UInt16(tags.count))
        out.append(be16: 0)
        out.append(be: UInt32(font.count))
        out.append(be16: 1)
        out.append(be16: 0)
        out.append(Data(count: 20))  // no metadata or private block
        return out + directory + body
    }

    static func deflate(_ data: Data) throws -> Data {
        var length = compressBound(uLong(data.count))
        var out = Data(count: Int(length))
        let status = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compress2(
                    dst.bindMemory(to: Bytef.self).baseAddress, &length, src.bindMemory(to: Bytef.self).baseAddress, uLong(data.count), 9)
            }
        }
        guard status == Z_OK else { throw ConvertError(.internal, "zlib couldn't compress a font table.") }
        return out.prefix(Int(length))
    }

    /// The 63 tags WOFF2 encodes in one byte.
    static let knownTags = [
        "cmap", "head", "hhea", "hmtx", "maxp", "name", "OS/2", "post", "cvt ", "fpgm", "glyf", "loca", "prep", "CFF ", "VORG", "EBDT",
        "EBLC", "gasp", "hdmx", "kern", "LTSH", "PCLT", "VDMX", "vhea", "vmtx", "BASE", "GDEF", "GPOS", "GSUB", "EBSC", "JSTF", "MATH",
        "CBDT", "CBLC", "COLR", "CPAL", "SVG ", "sbix", "acnt", "avar", "bdat", "bloc", "bsln", "cvar", "fdsc", "feat", "fmtx", "fvar",
        "gvar", "hsty", "just", "lcar", "mort", "morx", "opbd", "prop", "trak", "Zapf", "Silf", "Glat", "Gloc", "Feat", "Sill",
    ]

    /// WOFF2 with null transforms: one Brotli stream of every table, in tag order.
    static func woff2(_ face: Face) throws -> Data {
        // WOFF2 requires head flag bit 11 ("modified by a lossless transform"), and that change voids any signature.
        var face = face
        face.tables["DSIG"] = nil
        if var head = face.tables["head"], head.count >= 18 {
            head[head.startIndex + 16] |= 0x08
            face.tables["head"] = head
        }
        let font = sfnt(face)
        let final = try sfntFace(font, at: 0)
        let tags = final.tables.keys.sorted()
        var directory = Data(), stream = Data()
        for t in tags {
            let table = final.tables[t]!
            // Bits 6–7 are the transform version: 3 is "none" for glyf and loca, 0 is "none" for everything else.
            let version: UInt8 = t == "glyf" || t == "loca" ? 3 << 6 : 0
            if let known = knownTags.firstIndex(of: t) {
                directory.append(UInt8(known) | version)
            } else {
                directory.append(63 | version)
                directory.append(be: tagValue(t))
            }
            directory.append(base128(UInt32(table.count)))
            stream.append(table)
        }
        let compressed = try brotli(stream)
        let headerSize = 48
        // The file, not the compressed block, is padded to a multiple of four.
        let unpadded = headerSize + directory.count + compressed.count
        let length = unpadded + (4 - unpadded % 4) % 4
        var out = Data()
        out.append(be: 0x774F_4632)
        out.append(be: face.flavor)
        out.append(be: UInt32(length))
        out.append(be16: UInt16(tags.count))
        out.append(be16: 0)
        out.append(be: UInt32(font.count))
        out.append(be: UInt32(compressed.count))
        out.append(be16: 1)
        out.append(be16: 0)
        out.append(Data(count: 20))  // no metadata or private block
        return out + directory + compressed + Data(count: length - unpadded)
    }

    static func base128(_ value: UInt32) -> Data {
        var bytes: [UInt8] = [UInt8(value & 0x7F)]
        var v = value >> 7
        while v > 0 {
            bytes.insert(UInt8(v & 0x7F) | 0x80, at: 0)
            v >>= 7
        }
        return Data(bytes)
    }

    static func brotli(_ data: Data) throws -> Data {
        // An empty buffer has no base address; a font whose tables are all empty gets here with nothing.
        guard !data.isEmpty else { throw ConvertError(.corruptInput, "This font has no table data to compress.") }
        let capacity = data.count + data.count / 2 + 1024
        var out = Data(count: capacity)
        let written = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(
                    dst.bindMemory(to: UInt8.self).baseAddress!, capacity, src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil,
                    COMPRESSION_BROTLI)
            }
        }
        guard written > 0 else { throw ConvertError(.internal, "Brotli couldn't compress the font.") }
        return out.prefix(written)
    }

    // MARK: Bytes

    static func tag(_ v: UInt32) -> String { String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) }, as: UTF8.self) }
    static func tagValue(_ s: String) -> UInt32 { Array(s.utf8.prefix(4)).reduce(0) { $0 << 8 | UInt32($1) } }
}

nonisolated func be16(_ d: Data, _ i: Int) -> UInt16 {
    i + 1 < d.count ? UInt16(d[d.startIndex + i]) << 8 | UInt16(d[d.startIndex + i + 1]) : 0
}

nonisolated func be32(_ d: Data, _ i: Int) -> UInt32 { UInt32(be16(d, i)) << 16 | UInt32(be16(d, i + 2)) }

nonisolated extension Data {
    mutating func append(be value: UInt32) { append(contentsOf: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }) }
    mutating func append(be16 value: UInt16) { append(contentsOf: [UInt8(value >> 8), UInt8(truncatingIfNeeded: value)]) }
}
