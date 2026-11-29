import Foundation

/// Formula text from BIFF8 formula tokens (`rgce`): cell and range references, constants, the
/// common operators and functions. Anything else (shared formulas, names, other sheets, rare
/// functions) gives `nil`, and the reader keeps the cell's cached value instead.
nonisolated enum XLSFormula {
    /// Function index → name and fixed argument count (`nil`: the token carries the count).
    static let functions: [Int: (name: String, args: Int?)] = [
        0: ("COUNT", nil), 1: ("IF", nil), 2: ("ISNA", 1), 3: ("ISERROR", 1), 4: ("SUM", nil), 5: ("AVERAGE", nil),
        6: ("MIN", nil), 7: ("MAX", nil), 8: ("ROW", nil), 9: ("COLUMN", nil), 15: ("SIN", 1), 16: ("COS", 1), 17: ("TAN", 1),
        19: ("PI", 0), 20: ("SQRT", 1), 21: ("EXP", 1), 22: ("LN", 1), 23: ("LOG10", 1), 24: ("ABS", 1), 25: ("INT", 1),
        26: ("SIGN", 1), 27: ("ROUND", 2), 29: ("INDEX", nil), 30: ("REPT", 2), 31: ("MID", 3), 32: ("LEN", 1),
        33: ("VALUE", 1), 34: ("TRUE", 0), 35: ("FALSE", 0), 36: ("AND", nil), 37: ("OR", nil), 38: ("NOT", 1),
        39: ("MOD", 2), 48: ("TEXT", 2), 65: ("DATE", 3), 66: ("TIME", 3), 67: ("DAY", 1), 68: ("MONTH", 1),
        69: ("YEAR", 1), 70: ("WEEKDAY", nil), 71: ("HOUR", 1), 72: ("MINUTE", 1), 73: ("SECOND", 1), 76: ("ROWS", 1),
        77: ("COLUMNS", 1), 100: ("CHOOSE", nil), 101: ("HLOOKUP", nil), 102: ("VLOOKUP", nil), 109: ("LOG", nil),
        111: ("CHAR", 1), 112: ("LOWER", 1), 113: ("UPPER", 1), 114: ("PROPER", 1), 115: ("LEFT", nil), 116: ("RIGHT", nil),
        117: ("EXACT", 2), 118: ("TRIM", 1), 119: ("REPLACE", 4), 120: ("SUBSTITUTE", nil), 121: ("CODE", 1),
        124: ("FIND", nil), 126: ("ISERR", 1), 127: ("ISTEXT", 1), 128: ("ISNUMBER", 1), 129: ("ISBLANK", 1),
        169: ("COUNTA", nil), 183: ("PRODUCT", nil), 212: ("ROUNDUP", 2), 213: ("ROUNDDOWN", 2), 336: ("CONCATENATE", nil),
        337: ("POWER", 2), 345: ("SUMIF", nil), 346: ("COUNTIF", 2),
    ]

    static let binary: [UInt8: String] = [
        0x03: "+", 0x04: "-", 0x05: "*", 0x06: "/", 0x07: "^", 0x08: "&", 0x09: "<", 0x0A: "<=", 0x0B: "=", 0x0C: ">=",
        0x0D: ">", 0x0E: "<>",
    ]

    /// The formula text without the leading "=", or `nil` when a token isn't understood.
    static func decode(_ rgce: ArraySlice<UInt8>) -> String? {
        var stack: [String] = []
        var i = rgce.startIndex
        let end = rgce.endIndex
        func take(_ n: Int) -> ArraySlice<UInt8>? {
            guard i + n <= end else { return nil }
            defer { i += n }
            return rgce[i..<(i + n)]
        }
        func u16(_ b: ArraySlice<UInt8>) -> Int { Int(b[b.startIndex]) | Int(b[b.startIndex + 1]) << 8 }
        func ref(_ row: Int, _ col: Int) -> String {
            let column = col & 0x3FFF
            return (col & 0x4000 == 0 ? "$" : "") + CellRef.columnName(column) + (col & 0x8000 == 0 ? "$" : "") + String(row + 1)
        }
        while i < end {
            let ptg = rgce[i]
            i += 1
            if let op = binary[ptg] {
                guard stack.count >= 2 else { return nil }
                let b = stack.removeLast(), a = stack.removeLast()
                stack.append(a + op + b)
                continue
            }
            switch ptg {
            case 0x12, 0x13:
                guard let a = stack.popLast() else { return nil }
                stack.append((ptg == 0x12 ? "+" : "-") + a)
            case 0x14:
                guard let a = stack.popLast() else { return nil }
                stack.append(a + "%")
            case 0x15:
                guard let a = stack.popLast() else { return nil }
                stack.append("(" + a + ")")
            case 0x16: stack.append("")
            case 0x17:
                guard let head = take(2) else { return nil }
                let count = Int(head[head.startIndex]), wide = head[head.startIndex + 1] & 1 != 0
                guard let bytes = take(wide ? count * 2 : count) else { return nil }
                let units =
                    wide
                    ? stride(from: bytes.startIndex, to: bytes.endIndex, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
                    : bytes.map { UInt16($0) }
                let text = String(decoding: units, as: UTF16.self)
                stack.append("\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"")
            case 0x19:
                guard let attr = take(3) else { return nil }
                let flags = attr[attr.startIndex], data = u16(attr.dropFirst())
                if flags & 0x04 != 0 {  // CHOOSE's jump table
                    guard take((data + 1) * 2) != nil else { return nil }
                } else if flags & 0x10 != 0 {  // SUM of one argument
                    guard let a = stack.popLast() else { return nil }
                    stack.append("SUM(" + a + ")")
                }  // volatile, IF and skip markers, spaces: no text
            case 0x1C:
                guard let e = take(1) else { return nil }
                stack.append(XLSReader.boolOrError(e[e.startIndex], isError: true))
            case 0x1D:
                guard let v = take(1) else { return nil }
                stack.append(v[v.startIndex] != 0 ? "TRUE" : "FALSE")
            case 0x1E:
                guard let v = take(2) else { return nil }
                stack.append(String(u16(v)))
            case 0x1F:
                guard let v = take(8) else { return nil }
                let bits = v.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                stack.append(CellValue.plainNumberText(Double(bitPattern: bits)))
            case 0x24, 0x44, 0x64:
                guard let v = take(4) else { return nil }
                stack.append(ref(u16(v), u16(v.dropFirst(2))))
            case 0x25, 0x45, 0x65:
                guard let v = take(8) else { return nil }
                let first = ref(u16(v), u16(v.dropFirst(4))), last = ref(u16(v.dropFirst(2)), u16(v.dropFirst(6)))
                stack.append(first + ":" + last)
            case 0x2A, 0x4A, 0x6A:
                guard take(4) != nil else { return nil }
                stack.append("#REF!")
            case 0x2B, 0x4B, 0x6B:
                guard take(8) != nil else { return nil }
                stack.append("#REF!")
            case 0x21, 0x41, 0x61, 0x22, 0x42, 0x62:
                let variable = ptg & 0x1F == 0x02
                var argc: Int?
                if variable {
                    guard let n = take(1) else { return nil }
                    argc = Int(n[n.startIndex] & 0x7F)
                }
                guard let index = take(2).map(u16), index & 0x8000 == 0, let function = functions[index],
                    let count = argc ?? function.args, stack.count >= count
                else { return nil }
                let args = stack.suffix(count)
                stack.removeLast(count)
                stack.append(function.name + "(" + args.joined(separator: ",") + ")")
            default:
                return nil  // shared formulas, names, other sheets, arrays…
            }
        }
        return stack.count == 1 ? stack[0] : nil
    }

    /// Puts each decoded formula into `sheets`, but only where Folio's own engine computes the
    /// same value Excel saved; the rest keep their cached values. Returns how many were kept.
    static func adopt(_ decoded: [Int: [CellRef: String]], into sheets: inout [Sheet]) -> Int {
        guard !decoded.isEmpty else { return 0 }
        var cached: [CellKey: String] = [:]
        for index in sheets.indices {
            for (ref, text) in decoded[sheets[index].id] ?? [:] {
                cached[CellKey(sheetID: sheets[index].id, cell: ref)] = sheets[index].cells[ref] ?? ""
                sheets[index].setInput("=" + text, at: ref)
            }
        }
        let engine = FormulaEngine()
        engine.recalculateAll(Workbook(sheets: sheets))
        var kept = 0
        for (key, value) in cached {
            if same(engine.value(sheetID: key.sheetID, cell: key.cell) ?? .empty, value) {
                kept += 1
            } else if let index = sheets.firstIndex(where: { $0.id == key.sheetID }) {
                sheets[index].setInput(value, at: key.cell)
            }
        }
        return kept
    }

    static func same(_ computed: CellValue, _ cached: String) -> Bool {
        switch (computed, CellValue.literal(cached)) {
        case (.number(let a), .number(let b)): return abs(a - b) <= 1e-9 * max(1, abs(b))
        case (.bool(let a), .bool(let b)): return a == b
        case (.text(let a), .text(let b)): return a == b
        case (.error(let e), _): return e.rawValue == cached
        case (.empty, .empty): return true
        default: return false
        }
    }
}
