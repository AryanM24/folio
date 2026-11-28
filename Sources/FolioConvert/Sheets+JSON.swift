import FolioCode
import FolioSheets
import Foundation

/// JSON as a sheet: an array of flat objects (the keys are the header row) or an array of arrays.
///
/// Parsed with `DataTools` because `JSONSerialization` forgets key order, and the key order is the column order.
/// JSON Lines (one value per line) reads the same way.
nonisolated enum JSONSheet {
    typealias Value = DataTools.Value

    // MARK: Writing

    /// An array of objects keyed by the first row. Blank or repeated keys get a column name.
    static func json(_ rows: [[CellValue]]) -> String {
        guard let header = rows.first else { return "[]" }
        let width = rows.map(\.count).max() ?? 0
        var keys: [String] = []
        for c in 0..<width {
            var key = c < header.count ? SheetConverter.display(header[c]) : ""
            if key.isEmpty { key = "column \(CellRef.columnName(c))" }
            var unique = key
            var n = 2
            while keys.contains(unique) {
                unique = "\(key) \(n)"
                n += 1
            }
            keys.append(unique)
        }
        let objects = rows.dropFirst().map { row in
            "{" + keys.indices.map { c in quote(keys[c]) + ":" + scalar(c < row.count ? row[c] : .empty) }.joined(separator: ",") + "}"
        }
        let minified = "[" + objects.joined(separator: ",") + "]"
        return ((try? JSONTools.format(minified)) ?? minified) + "\n"
    }

    /// JSON Lines: one object per row, keyed by the first row.
    static func jsonl(_ rows: [[CellValue]]) -> String {
        let pretty = json(rows)
        guard case .array(let objects)? = try? DataTools.parseJSON(Data(pretty.utf8)) else { return "" }
        return objects.map { DataTools.json($0, pretty: false) + "\n" }.joined()
    }

    static func scalar(_ value: CellValue) -> String {
        switch value {
        case .empty: "null"
        case .number(let n): CellValue.plainNumberText(n)
        case .bool(let b): b ? "true" : "false"
        case .text(let s): quote(s)
        case .error(let e): quote(e.rawValue)
        }
    }

    static func quote(_ s: String) -> String { DataTools.quote(s) }

    // MARK: Reading

    static func workbook(from data: Data) throws -> Workbook {
        let root: Value
        do { root = try DataTools.parseJSON(data) } catch { throw ConvertError(.corruptInput, error.message) }
        guard case .array(let items) = root else {
            throw ConvertError(.corruptInput, "Folio reads JSON that is an array of objects or an array of arrays.")
        }
        return try workbook(items: items)
    }

    /// JSON Lines: one object (or array) per line; blank lines are skipped.
    static func workbook(lines data: Data) throws -> Workbook {
        var items: [Value] = []
        for (n, line) in data.split(separator: 0x0A, omittingEmptySubsequences: false).enumerated() {
            let trimmed = line.drop { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D || $0 == 0xEF || $0 == 0xBB || $0 == 0xBF }
            guard !trimmed.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) else { continue }
            do { items.append(try DataTools.parseJSON(Data(trimmed))) } catch {
                throw ConvertError(.corruptInput, "Line \(n + 1) isn't JSON: \(error.message)")
            }
        }
        return try workbook(items: items)
    }

    static func workbook(items: [Value]) throws -> Workbook {
        var cells: [CellRef: String] = [:]
        if items.allSatisfy({ if case .object = $0 { true } else { false } }) {
            var columns: [String: Int] = [:]
            var order: [String] = []
            for case .object(let pairs) in items {
                for (key, _) in pairs where columns[key] == nil {
                    columns[key] = order.count
                    order.append(key)
                }
            }
            for (c, key) in order.enumerated() { cells[CellRef(row: 0, col: c)] = input(.string(key)) }
            for (r, item) in items.enumerated() {
                guard case .object(let pairs) = item else { continue }
                for (key, value) in pairs {
                    cells[CellRef(row: r + 1, col: columns[key]!)] = input(value)
                }
            }
        } else if items.allSatisfy({ if case .array = $0 { true } else { false } }) {
            for (r, item) in items.enumerated() {
                guard case .array(let values) = item else { continue }
                for (c, value) in values.enumerated() { cells[CellRef(row: r, col: c)] = input(value) }
            }
        } else {
            throw ConvertError(.corruptInput, "Folio reads JSON that is an array of objects or an array of arrays.")
        }
        cells = cells.filter { !$0.value.isEmpty }
        var sheet = Sheet(id: 0, name: "Sheet 1")
        sheet.replaceAll(cells: cells, styles: [:])
        return Workbook(sheets: [sheet])
    }

    /// The raw cell input that means exactly this JSON value. Strings that would read as a
    /// number, boolean, error or formula get the apostrophe that keeps them text.
    static func input(_ value: Value) -> String {
        switch value {
        case .null: return ""
        case .bool(let b): return b ? "TRUE" : "FALSE"
        case .number(let n): return n
        case .string(let s):
            if s.hasPrefix("=") || s.hasPrefix("'") || CellValue.literal(s) != .text(s) { return "'" + s }
            return s
        case .array, .object: return "'" + DataTools.json(value, pretty: false)  // nested values are kept as their JSON text
        }
    }
}
