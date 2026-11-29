public import Foundation

/// Reads legacy Excel workbooks (.xls): BIFF8 (Excel 97–2003) and BIFF5 (Excel 5/95) inside a compound file.
///
/// Values come across as stored: shared and inline strings, numbers, RK/MULRK numbers, booleans, errors and the
/// results of formulas. A formula's text comes too when its BIFF8 tokens decode (common operators and functions) and
/// Folio computes the same value; otherwise its cached result is kept. Number formats mark dates, percentages and
/// currency. Charts, macros, styles and images are ignored. A password-protected workbook fails with
/// ``Failure/encrypted``.
public nonisolated enum XLSReader {
    public enum Failure: Error, LocalizedError, Equatable {
        case encrypted, unreadable(String)
        public var errorDescription: String? {
            switch self {
            case .encrypted: "This workbook is password-protected. Open it in Excel, remove the password and try again."
            case .unreadable(let why): "This isn't a readable Excel 97–2003 workbook: \(why)"
            }
        }
    }

    /// What the reader found, for converters that report what they dropped.
    public struct Report: Sendable {
        public var workbook: Workbook
        /// Cells that held a formula.
        public var formulas: Int
        /// Formulas whose text couldn't be brought over; their cached values were kept.
        public var formulaValuesOnly: Int = 0
        /// Chart and macro sheets left out.
        public var skippedSheets: Int
    }

    public static func read(_ data: Data) throws(Failure) -> Workbook { try readReport(data).workbook }

    public static func readReport(_ data: Data) throws(Failure) -> Report {
        let file: CompoundFile
        let stream: [UInt8]
        do {
            file = try CompoundFile(data)
            guard let s = try file.stream(named: "Workbook") ?? file.stream(named: "Book") else {
                throw Failure.unreadable("there's no workbook stream.")
            }
            stream = s
        } catch let failure as Failure {
            throw failure
        } catch {
            throw .unreadable(error.localizedDescription)
        }
        if file.entries.contains(where: { $0.name == "EncryptionInfo" }) { throw .encrypted }
        var parser = Parser(stream: stream)
        return try parser.workbook()
    }

    // MARK: Records

    enum Record: UInt16 {
        case formula = 0x0006, eof = 0x000A, filePass = 0x002F, dateMode = 0x0022, `continue` = 0x003C
        case codePage = 0x0042, boundSheet = 0x0085, mulRK = 0x00BD, rString = 0x00D6, xf = 0x00E0
        case sst = 0x00FC, labelSST = 0x00FD, number = 0x0203, label = 0x0204, boolErr = 0x0205
        case string = 0x0207, rk = 0x027E, format = 0x041E, bof = 0x0809
    }

    struct Parser {
        let stream: [UInt8]
        var biff8 = true
        var encoding = String.Encoding.windowsCP1252
        var date1904 = false
        var strings: [String] = []
        var xfFormats: [Int] = []
        var formats: [Int: String] = [:]
        var formulas = 0
        /// Decoded formula text by sheet id, adopted once the workbook is read.
        var decoded: [Int: [CellRef: String]] = [:]

        init(stream: [UInt8]) { self.stream = stream }

        /// The record at `offset`: type, body and where the next one starts.
        func record(at offset: Int) -> (type: UInt16, body: ArraySlice<UInt8>, next: Int)? {
            guard offset + 4 <= stream.count else { return nil }
            let type = u16(stream[...], offset), length = Int(u16(stream[...], offset + 2))
            let end = min(offset + 4 + length, stream.count)
            return (type, stream[(offset + 4)..<end], end)
        }

        mutating func workbook() throws(Failure) -> Report {
            guard let bof = record(at: 0), bof.type == Record.bof.rawValue || bof.type & 0xFF == 0x09 else {
                throw .unreadable("the workbook stream doesn't start with a BOF record.")
            }
            biff8 = bof.body.count >= 2 && u16(bof.body, bof.body.startIndex) == 0x0600
            guard bof.type == Record.bof.rawValue else { throw .unreadable("only Excel 5 and later files can be read.") }

            // Globals: sheet list, shared strings, formats.
            var sheets: [(name: String, offset: Int)] = []
            var skipped = 0
            var offset = bof.next
            while let r = record(at: offset) {
                offset = r.next
                let b = r.body
                switch Record(rawValue: r.type) {
                case .eof: break
                case .filePass: throw .encrypted
                case .codePage:
                    let page = u16(b, b.startIndex)
                    if !biff8, page != 1200 {
                        let cf = CFStringConvertWindowsCodepageToEncoding(UInt32(page))
                        if cf != kCFStringEncodingInvalidId {
                            encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                        }
                    }
                    continue
                case .dateMode: date1904 = u16(b, b.startIndex) == 1; continue
                case .boundSheet:
                    guard b.count >= 8 else { continue }
                    let position = Int(u32(b, b.startIndex))
                    if b[b.startIndex + 5] != 0 { skipped += 1; continue }  // chart, macro or VB module
                    var reader = Reader(parts: [b.dropFirst(6)], encoding: encoding)
                    let name = biff8 ? reader.unicode(lengthBytes: 1) : reader.byteString(lengthBytes: 1)
                    sheets.append((name, position))
                    continue
                case .sst:
                    var parts = [b]
                    var next = offset
                    while let c = record(at: next), c.type == Record.continue.rawValue {
                        parts.append(c.body)
                        next = c.next
                    }
                    offset = next
                    var reader = Reader(parts: parts, encoding: encoding)
                    reader.skip(4)
                    let unique = Int(reader.u32())
                    strings.reserveCapacity(min(unique, 1 << 20))
                    for _ in 0..<unique where !reader.atEnd { strings.append(reader.richString()) }
                    continue
                case .xf:
                    xfFormats.append(b.count >= 4 ? Int(u16(b, b.startIndex + 2)) : 0)
                    continue
                case .format:
                    guard b.count >= 3 else { continue }
                    var reader = Reader(parts: [b.dropFirst(2)], encoding: encoding)
                    formats[Int(u16(b, b.startIndex))] = biff8 ? reader.unicode(lengthBytes: 2) : reader.byteString(lengthBytes: 1)
                    continue
                default: continue
                }
                break  // EOF of the globals
            }

            var used = Set<String>()
            var out: [Sheet] = []
            for (i, entry) in sheets.enumerated() {
                let name = TableSheet.uniqueName(entry.name, in: &used)
                out.append(try sheet(id: i, name: name, at: entry.offset))
            }
            if out.isEmpty { out = [Sheet(id: 0, name: "Sheet 1")] }
            let kept = XLSFormula.adopt(decoded, into: &out)
            return Report(workbook: Workbook(sheets: out), formulas: formulas, formulaValuesOnly: formulas - kept, skippedSheets: skipped)
        }

        mutating func sheet(id: Int, name: String, at start: Int) throws(Failure) -> Sheet {
            guard let bof = record(at: start), bof.type == Record.bof.rawValue else {
                throw .unreadable("sheet “\(name)” isn't where the workbook says it is.")
            }
            var cells: [CellRef: String] = [:]
            var styles: [CellRef: CellStyle] = [:]
            var pendingString: CellRef?
            var offset = bof.next
            var depth = 0  // embedded BOF/EOF pairs (charts inside a sheet)

            func put(_ b: ArraySlice<UInt8>, _ input: String, xf: Int? = nil) {
                let ref = CellRef(row: Int(u16(b, b.startIndex)), col: Int(u16(b, b.startIndex + 2)))
                guard !input.isEmpty else { return }
                cells[ref] = input
                if let xf, let style = style(xf) { styles[ref] = style }
            }

            while let r = record(at: offset) {
                offset = r.next
                let b = r.body
                switch Record(rawValue: r.type) {
                case .bof: depth += 1
                case .eof:
                    if depth == 0 { break }
                    depth -= 1
                    continue
                case .labelSST where b.count >= 10:
                    let index = Int(u32(b, b.startIndex + 6))
                    put(b, TableSheet.text(index < strings.count ? strings[index] : ""))
                case .label where b.count >= 8, .rString where b.count >= 8:
                    var reader = Reader(parts: [b.dropFirst(6)], encoding: encoding)
                    put(b, TableSheet.text(biff8 ? reader.unicode(lengthBytes: 2) : reader.byteString(lengthBytes: 2)))
                case .number where b.count >= 14:
                    put(b, numberInput(f64(b, b.startIndex + 6), xf: xf(b)), xf: xf(b))
                case .rk where b.count >= 10:
                    put(b, numberInput(rk(u32(b, b.startIndex + 6)), xf: xf(b)), xf: xf(b))
                case .mulRK where b.count >= 6:
                    let row = u16(b, b.startIndex), first = Int(u16(b, b.startIndex + 2))
                    let count = (b.count - 6) / 6
                    for i in 0..<count {
                        let at = b.startIndex + 4 + i * 6
                        let x = Int(u16(b, at))
                        let col = first + i
                        let ref = CellRef(row: Int(row), col: col)
                        cells[ref] = numberInput(rk(u32(b, at + 2)), xf: x)
                        if let style = style(x) { styles[ref] = style }
                    }
                case .boolErr where b.count >= 8:
                    put(b, boolOrError(b[b.startIndex + 6], isError: b[b.startIndex + 7] != 0))
                case .formula where b.count >= 20:
                    formulas += 1
                    if biff8, b.count >= 22 {
                        let length = Int(u16(b, b.startIndex + 20)), start = b.startIndex + 22
                        if start + length <= b.endIndex, let text = XLSFormula.decode(b[start..<(start + length)]) {
                            decoded[id, default: [:]][CellRef(row: Int(u16(b, b.startIndex)), col: Int(u16(b, b.startIndex + 2)))] = text
                        }
                    }
                    let v = b.startIndex + 6
                    if b[v + 6] == 0xFF, b[v + 7] == 0xFF {
                        switch b[v] {
                        case 0: pendingString = CellRef(row: Int(u16(b, b.startIndex)), col: Int(u16(b, b.startIndex + 2)))
                        case 1: put(b, b[v + 2] != 0 ? "TRUE" : "FALSE")
                        case 2: put(b, boolOrError(b[v + 2], isError: true))
                        default: break  // empty string
                        }
                    } else {
                        put(b, numberInput(f64(b, v), xf: xf(b)), xf: xf(b))
                    }
                case .string:
                    guard let ref = pendingString else { continue }
                    pendingString = nil
                    var reader = Reader(parts: [b], encoding: encoding)
                    let s = biff8 ? reader.unicode(lengthBytes: 2) : reader.byteString(lengthBytes: 2)
                    if !s.isEmpty { cells[ref] = TableSheet.text(s) }
                default: break
                }
                if r.type == Record.eof.rawValue, depth == 0 { break }
            }
            var sheet = Sheet(id: id, name: name)
            sheet.replaceAll(cells: cells, styles: styles)
            return sheet
        }

        func xf(_ b: ArraySlice<UInt8>) -> Int { Int(u16(b, b.startIndex + 4)) }

        /// Dates move from the 1904 system to the 1900 one Folio uses.
        func numberInput(_ n: Double, xf: Int) -> String {
            if date1904, kind(xf) == .date { return TableSheet.number(n + 1462) }
            return TableSheet.number(n)
        }

        func style(_ xf: Int) -> CellStyle? {
            let k = kind(xf)
            return k == .general ? nil : CellStyle(numberFormat: k)
        }

        func kind(_ xf: Int) -> NumberFormat {
            guard xf < xfFormats.count else { return .general }
            let id = xfFormats[xf]
            switch id {
            case 14...22, 45...47: return .date
            case 9, 10: return .percent
            case 5...8: return .currency
            default:
                guard let code = formats[id] else { return .general }
                return XLSReader.kind(ofFormat: code)
            }
        }
    }

    /// What a custom number format shows: date and time codes (d, m, y, h, s outside quotes and brackets),
    /// a percent sign, or a currency symbol.
    static func kind(ofFormat code: String) -> NumberFormat {
        var quoted = false, bracket = false, escaped = false
        var date = false, percent = false, currency = false
        for ch in code {
            if escaped { escaped = false; continue }
            switch ch {
            case "\\": escaped = true
            case "\"": quoted.toggle()
            case "[": bracket = true
            case "]": bracket = false
            default:
                guard !quoted, !bracket else {
                    if bracket, "$€£¥".contains(ch) { currency = true }
                    continue
                }
                if "dmyhsDMYHS".contains(ch) { date = true }
                if ch == "%" { percent = true }
                if "$€£¥".contains(ch) { currency = true }
            }
        }
        if code.lowercased() == "general" { return .general }
        return date ? .date : percent ? .percent : currency ? .currency : .general
    }

    static func boolOrError(_ value: UInt8, isError: Bool) -> String {
        guard isError else { return value != 0 ? "TRUE" : "FALSE" }
        switch value {
        case 0x07: return "#DIV/0!"
        case 0x0F: return "#VALUE!"
        case 0x17: return "#REF!"
        case 0x1D: return "#NAME?"
        case 0x24: return "#NUM!"
        case 0x2A: return "#N/A"
        default: return TableSheet.text("#NULL!")
        }
    }

    /// An RK number: a 30-bit integer or the top 30 bits of a double, optionally divided by 100.
    static func rk(_ raw: UInt32) -> Double {
        var n: Double
        if raw & 2 != 0 {
            n = Double(Int32(bitPattern: raw) >> 2)
        } else {
            n = Double(bitPattern: UInt64(raw & 0xFFFF_FFFC) << 32)
        }
        if raw & 1 != 0 { n /= 100 }
        return n
    }

    /// Reads strings that may run across CONTINUE records, which restart the character data with a new flags byte.
    struct Reader {
        var parts: [ArraySlice<UInt8>]
        var part = 0
        var index: Int
        let encoding: String.Encoding

        init(parts: [ArraySlice<UInt8>], encoding: String.Encoding) {
            self.parts = parts.isEmpty ? [[]] : parts
            self.encoding = encoding
            index = self.parts[0].startIndex
        }

        var atEnd: Bool {
            var p = part, i = index
            while p < parts.count {
                if i < parts[p].endIndex { return false }
                p += 1
                if p < parts.count { i = parts[p].startIndex }
            }
            return true
        }

        /// Moves to the next part when this one is used up; `false` at the very end.
        mutating func ensure() -> Bool {
            while index >= parts[part].endIndex {
                guard part + 1 < parts.count else { return false }
                part += 1
                index = parts[part].startIndex
            }
            return true
        }

        mutating func byte() -> UInt8 {
            guard ensure() else { return 0 }
            defer { index += 1 }
            return parts[part][index]
        }

        mutating func u16() -> UInt16 { UInt16(byte()) | UInt16(byte()) << 8 }
        mutating func u32() -> UInt32 { UInt32(u16()) | UInt32(u16()) << 16 }
        mutating func skip(_ n: Int) { for _ in 0..<n { _ = byte() } }

        /// `count` characters, picking up a new flags byte at each CONTINUE boundary.
        mutating func characters(_ count: Int, highByte: Bool) -> String {
            var units: [UInt16] = []
            units.reserveCapacity(count)
            var wide = highByte
            while units.count < count {
                if index >= parts[part].endIndex {
                    guard part + 1 < parts.count else { break }
                    part += 1
                    index = parts[part].startIndex
                    wide = byte() & 1 != 0
                }
                units.append(wide ? u16() : UInt16(byte()))
            }
            return String(decoding: units, as: UTF16.self)
        }

        /// BIFF8 XLUnicodeString (or ShortXLUnicodeString with a 1-byte length).
        mutating func unicode(lengthBytes: Int) -> String {
            let count = lengthBytes == 1 ? Int(byte()) : Int(u16())
            let flags = byte()
            var runs = 0, ext = 0
            if flags & 0x08 != 0 { runs = Int(u16()) }
            if flags & 0x04 != 0 { ext = Int(u32()) }
            let s = characters(count, highByte: flags & 1 != 0)
            skip(runs * 4 + ext)
            return s
        }

        /// A shared string (XLUnicodeRichExtendedString).
        mutating func richString() -> String { unicode(lengthBytes: 2) }

        /// BIFF5 8-bit string in the workbook's code page.
        mutating func byteString(lengthBytes: Int) -> String {
            let count = lengthBytes == 1 ? Int(byte()) : Int(u16())
            let bytes = (0..<count).map { _ in byte() }
            return String(data: Data(bytes), encoding: encoding) ?? String(decoding: bytes, as: UTF8.self)
        }
    }
}

nonisolated private func u16(_ b: ArraySlice<UInt8>, _ i: Int) -> UInt16 {
    i + 1 < b.endIndex ? UInt16(b[i]) | UInt16(b[i + 1]) << 8 : 0
}

nonisolated private func u32(_ b: ArraySlice<UInt8>, _ i: Int) -> UInt32 { UInt32(u16(b, i)) | UInt32(u16(b, i + 2)) << 16 }

nonisolated private func f64(_ b: ArraySlice<UInt8>, _ i: Int) -> Double {
    Double(bitPattern: UInt64(u32(b, i)) | UInt64(u32(b, i + 4)) << 32)
}
