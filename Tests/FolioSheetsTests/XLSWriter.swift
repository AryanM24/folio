import Foundation

/// A test-only BIFF8 writer: a version 3 compound file holding one "Workbook" stream with just the records
/// the reader needs. macOS can't write .xls, so this is how the tests get one.
nonisolated enum XLSWriter {
    enum Cell {
        case sst(Int), number(Double, xf: UInt16 = 0), rk(UInt32), bool(Bool), error(UInt8)
        case formulaNumber(Double), formulaString(String)
        /// A cached number with these formula tokens (`rgce`).
        case formula(Double, [UInt8])
        case mulRK([UInt32])
    }

    static func record(_ type: UInt16, _ body: [UInt8]) -> [UInt8] { le16(type) + le16(UInt16(body.count)) + body }
    static func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
    static func le32(_ v: UInt32) -> [UInt8] { le16(UInt16(v & 0xFFFF)) + le16(UInt16(v >> 16)) }
    static func f64(_ d: Double) -> [UInt8] { le32(UInt32(d.bitPattern & 0xFFFF_FFFF)) + le32(UInt32(d.bitPattern >> 32)) }

    /// `XLUnicodeString` with a 2-byte length, stored as UTF-16 when it isn't Latin-1.
    static func unicode(_ s: String, lengthBytes: Int = 2) -> [UInt8] {
        let units = Array(s.utf16)
        let wide = units.contains { $0 > 0xFF }
        let length = lengthBytes == 1 ? [UInt8(units.count)] : le16(UInt16(units.count))
        return length + [wide ? 1 : 0] + (wide ? units.flatMap(le16) : units.map { UInt8($0) })
    }

    /// The workbook stream. `strings` go in the SST; the last one is split across a CONTINUE record.
    static func workbook(
        sheets: [(name: String, cells: [(row: UInt16, col: UInt16, cell: Cell)])], strings: [String], encrypted: Bool = false,
        date1904: Bool = false
    ) -> [UInt8] {
        var globals = record(0x0809, le16(0x0600) + le16(0x0005) + [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        if encrypted { globals += record(0x002F, [1, 0, 1, 0, 1, 0]) }
        globals += record(0x0042, le16(1200))
        globals += record(0x0022, le16(date1904 ? 1 : 0))
        // XF 0: General; XF 1: built-in date format 14; XF 2: a custom date format 164.
        globals += record(0x041E, le16(164) + unicode("yyyy-mm-dd"))
        for format: UInt16 in [0, 14, 164] { globals += record(0x00E0, le16(0) + le16(format) + Array(repeating: 0, count: 16)) }
        var boundSheetOffsets: [Int] = []
        for sheet in sheets {
            boundSheetOffsets.append(globals.count + 4)
            globals += record(0x0085, le32(0) + [0, 0] + unicode(sheet.name, lengthBytes: 1))
        }
        // SST, with the last string's characters split into a CONTINUE record (which repeats the flags byte).
        var sst = le32(UInt32(strings.count)) + le32(UInt32(strings.count))
        for s in strings.dropLast() { sst += unicode(s) }
        if let last = strings.last {
            let full = unicode(last)
            let header = 3, split = header + (full.count - header) / 2
            sst += Array(full[..<split])
            globals += record(0x00FC, sst)
            globals += record(0x003C, [full[2]] + Array(full[split...]))
        } else {
            globals += record(0x00FC, sst)
        }
        globals += record(0x000A, [])

        var stream = globals
        for (i, sheet) in sheets.enumerated() {
            let position = le32(UInt32(stream.count))
            stream.replaceSubrange(boundSheetOffsets[i]..<boundSheetOffsets[i] + 4, with: position)
            stream += record(0x0809, le16(0x0600) + le16(0x0010) + Array(repeating: 0, count: 12))
            for (row, col, cell) in sheet.cells {
                let head = le16(row) + le16(col)
                switch cell {
                case .sst(let index): stream += record(0x00FD, head + le16(0) + le32(UInt32(index)))
                case .number(let d, let xf): stream += record(0x0203, head + le16(xf) + f64(d))
                case .rk(let raw): stream += record(0x027E, head + le16(0) + le32(raw))
                case .bool(let b): stream += record(0x0205, head + le16(0) + [b ? 1 : 0, 0])
                case .error(let code): stream += record(0x0205, head + le16(0) + [code, 1])
                case .formulaNumber(let d): stream += record(0x0006, join(head, le16(0), f64(d), formulaTail))
                case .formula(let d, let rgce):
                    stream += record(0x0006, join(head, le16(0), f64(d), le16(0), le32(0), le16(UInt16(rgce.count)), rgce))
                case .formulaString(let s):
                    stream += record(0x0006, join(head, le16(0), [0, 0, 0, 0, 0, 0, 0xFF, 0xFF], formulaTail))
                    stream += record(0x0207, unicode(s))
                case .mulRK(let values):
                    stream += record(0x00BD, head + values.flatMap { le16(0) + le32($0) } + le16(col + UInt16(values.count) - 1))
                }
            }
            stream += record(0x000A, [])
        }
        return stream
    }

    /// grbit, chn, then a one-token formula (`1`), as Excel writes it.
    static let formulaTail: [UInt8] = join(le16(0), le32(0), le16(3), [0x1E, 1, 0])

    static func join(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

    static func truncated(_ data: Data, by n: Int) -> Data { data.dropLast(n) }

    /// Wraps a stream in a version 3 compound file: header, one FAT sector, one directory sector, then the stream.
    static func compoundFile(_ stream: [UInt8], name: String = "Workbook") -> Data {
        var body = stream
        if body.count < 4096 { body += Array(repeating: 0, count: 4096 - body.count) }  // stay out of the mini stream
        body += Array(repeating: 0, count: (512 - body.count % 512) % 512)
        let sectors = body.count / 512
        precondition(sectors + 2 <= 128, "test stream too large")

        var header: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] + Array(repeating: 0, count: 16)
        header += [0x3E, 3, 0xFFFE, 9, 6, 0, 0, 0].flatMap(le16)
        header += [0, 1, 1, 0, 4096, 0xFFFF_FFFE, 0, 0xFFFF_FFFE, 0].flatMap(le32)
        header += le32(0) + Array((0..<108).flatMap { _ in le32(0xFFFF_FFFF) })

        var fat = le32(0xFFFF_FFFD) + le32(0xFFFF_FFFE)
        for s in 0..<sectors { fat += le32(s == sectors - 1 ? 0xFFFF_FFFE : UInt32(s + 3)) }
        while fat.count < 512 { fat += le32(0xFFFF_FFFF) }

        func entry(_ name: String, type: UInt8, child: UInt32, start: UInt32, size: UInt32) -> [UInt8] {
            var e = name.utf16.flatMap(le16) + [0, 0]
            let nameLength = UInt16(e.count)
            e += Array(repeating: 0, count: 64 - e.count)
            e += le16(nameLength) + [type, 1] + le32(0xFFFF_FFFF) + le32(0xFFFF_FFFF) + le32(child)
            e += Array(repeating: 0, count: 36) + le32(start) + le32(size) + le32(0)
            return e
        }
        var directory = entry("Root Entry", type: 5, child: 1, start: 0xFFFF_FFFE, size: 0)
        // padded: real files keep streams under 4 KB in the mini stream
        directory += entry(name, type: 2, child: 0xFFFF_FFFF, start: 2, size: UInt32(body.count))
        directory += Array(repeating: 0, count: 256)
        return Data(header + fat + directory + body)
    }
}
