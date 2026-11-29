import FolioConvert
import FolioSheets
import Foundation

// folio_sheet: typed cell values in, typed cell values out, with Folio's formula engine
// computing every formula. What agents otherwise write openpyxl or pandas for.

extension MCPTools {
    static let sheet = MCPTool(
        name: "folio_sheet",
        definition: definition(
            "folio_sheet", title: "Read or edit a spreadsheet",
            description:
                "Use instead of openpyxl, pandas or csv code. Reads xlsx, xls, ods, csv, tsv (and sqlite, ics, vcf as tables) into typed JSON: numbers stay numbers, dates come back as ISO strings, and formulas are computed by Folio's engine (with formulas=true you also get each formula's text). Pass set and/or append to edit: Folio writes a new file (output, or a free name next to the input; a path that doesn't exist yet becomes a new workbook) and returns the recomputed values of the cells you set plus any formula errors, so you can check your formulas in the same call. Never modifies the input.",
            input: [
                "type": "object",
                "properties": [
                    "path": [
                        "type": "string",
                        "description": "The spreadsheet. If it doesn't exist and you pass set or append, Folio creates it.",
                    ],
                    "sheet": ["type": "string", "description": "Sheet name. Default: the first sheet."],
                    "range": ["type": "string", "description": "A1 range to read, e.g. A1:D50 or B:D. Default: the used range."],
                    "header": [
                        "type": "boolean", "default": false,
                        "description": "Treat the range's first row as column names and return records (one object per row).",
                    ],
                    "formulas": ["type": "boolean", "default": false, "description": "Also return each formula's text by cell."],
                    "max_cells": ["type": "integer", "minimum": 1, "maximum": 200_000, "default": 20_000],
                    "set": [
                        "type": "object",
                        "description":
                            "Cells to write: {\"B2\": 42, \"C2\": \"=A2*B2\", \"Summary!A1\": \"Total\", \"A10\": [[1, 2], [3, 4]]}. A string starting with = is a formula, null clears, a 2-D array fills a block from that cell. Prefix text with ' to keep \"00123\" as text.",
                        "additionalProperties": true,
                    ],
                    "append": [
                        "type": "array", "items": ["type": "array"],
                        "description": "Rows to add under the last used row of sheet.",
                    ],
                    "output": [
                        "type": "string", "description": "Where to write the edited copy (.xlsx, .ods, .csv or .tsv). Never overwritten.",
                    ],
                ],
                "required": ["path"],
            ],
            output: [
                "type": "object",
                "properties": [
                    "path": ["type": "string"],
                    "sheets": ["type": "array", "items": ["type": "object"]],
                    "sheet": ["type": "string"], "range": ["type": "string"],
                    "columns": ["type": "array", "items": ["type": "string"]],
                    "values": ["type": "array", "items": ["type": "array"]],
                    "records": ["type": "array", "items": ["type": "object"]],
                    "formulas": ["type": "object"], "truncated": ["type": "boolean"],
                    "output": ["type": "string"], "written": ["type": "object"],
                    "formula_errors": ["type": "array", "items": ["type": "object"]],
                    "duration_ms": ["type": "integer"],
                ],
                "required": ["path", "sheets", "duration_ms"],
            ],
            readOnly: false, idempotent: false)
    ) { args, context in
        let edits = try SheetEdits(set: args.values["set"], append: args.values["append"])
        return await Agent.sheet(
            try args.requiredString("path"), sheet: try args.string("sheet"), range: try args.string("range"),
            header: try args.bool("header") ?? false, formulas: try args.bool("formulas") ?? false,
            maxCells: try args.int("max_cells", in: 1...200_000) ?? 20_000, edits: edits, output: try args.string("output"),
            context: context)
    }
}

/// The `set` and `append` arguments, validated before any file is touched.
nonisolated struct SheetEdits: Sendable {
    /// (sheet name or nil, top-left cell, rows of inputs)
    var blocks: [(sheet: String?, at: CellRef, rows: [[String]])] = []
    var append: [[String]] = []
    var isEmpty: Bool { blocks.isEmpty && append.isEmpty }

    init() {}

    init(set: JSONValue?, append: JSONValue?) throws {
        if let set, set != .null {
            guard let object = set.object else { throw ArgumentError("“set” must be an object of cell: value.") }
            for (key, value) in object.sorted(by: { $0.key < $1.key }) {
                let (sheet, a1) = Self.split(key)
                guard let cell = CellRef(a1: a1) else { throw ArgumentError("“\(key)” isn't a cell like B2 or Sheet2!B2.") }
                if let rows = value.array {
                    blocks.append(
                        (
                            sheet, cell,
                            try rows.map { row in
                                guard let row = row.array else { throw ArgumentError("“\(key)”: a block must be an array of row arrays.") }
                                return try row.map(Self.input)
                            }
                        ))
                } else {
                    blocks.append((sheet, cell, [[try Self.input(value)]]))
                }
            }
        }
        if let append, append != .null {
            guard let rows = append.array else { throw ArgumentError("“append” must be an array of row arrays.") }
            self.append = try rows.map { row in
                guard let row = row.array else { throw ArgumentError("“append” must be an array of row arrays.") }
                return try row.map(Self.input)
            }
        }
        let cells = blocks.reduce(0) { $0 + $1.rows.reduce(0) { $0 + $1.count } } + self.append.reduce(0) { $0 + $1.count }
        guard cells <= 1_000_000 else { throw ArgumentError("At most 1,000,000 cells per call.") }
    }

    /// "Sheet 2!B3" or "'My sheet'!B3" → ("Sheet 2", "B3").
    static func split(_ key: String) -> (String?, String) {
        guard let bang = key.lastIndex(of: "!") else { return (nil, key) }
        var name = String(key[..<bang])
        if name.count >= 2, name.hasPrefix("'"), name.hasSuffix("'") { name = String(name.dropFirst().dropLast()) }
        return (name, String(key[key.index(after: bang)...]))
    }

    /// What a JSON value means as cell input text.
    static func input(_ value: JSONValue) throws -> String {
        switch value {
        case .null: return ""
        case .string(let s): return s
        case .bool(let b): return b ? "TRUE" : "FALSE"
        case .int(let i): return String(i)
        case .double(let d): return CellValue.plainNumberText(d)
        case .array, .object: throw ArgumentError("A cell value must be a string, number, true/false or null.")
        }
    }
}

extension Agent {
    static func sheet(
        _ path: String, sheet sheetName: String? = nil, range rangeText: String? = nil, header: Bool = false, formulas: Bool = false,
        maxCells: Int = 20_000, edits: SheetEdits = SheetEdits(), output: String? = nil,
        context: ToolContext
    ) async -> ToolOutput {
        let start = ContinuousClock.now
        do {
            let url = try context.policy.check(path, .read)
            let exists = FileManager.default.fileExists(atPath: url.path)
            guard exists || !edits.isEmpty else { throw ConvertError(.notFound, "No file at \(path).") }
            guard let format = SpreadsheetFormat(fileExtension: url.pathExtension) else {
                throw ConvertError(
                    .unsupportedInput, "folio_sheet reads xlsx, xls, ods, csv, tsv, sqlite, ics and vcf, not “.\(url.pathExtension)”.",
                    hint: "Use folio_extract for other tables, or folio_convert to xlsx first.")
            }
            var workbook: Workbook
            if exists {
                let data = try Data(contentsOf: url)
                do { workbook = try format.read(data) } catch {
                    throw ConvertError(.corruptInput, "Couldn't read \(url.lastPathComponent): \(error.localizedDescription)")
                }
            } else {
                workbook = Workbook(sheets: [Sheet(id: 0, name: sheetName ?? "Sheet1")])
            }
            var index = 0
            if let sheetName {
                if let found = workbook.index(ofSheetNamed: sheetName) {
                    index = found
                } else if !edits.isEmpty {
                    index = workbook.addSheet(named: sheetName)
                } else {
                    throw ConvertError(
                        .unsupportedInput, "No sheet named “\(sheetName)”.",
                        hint: "Sheets: \(workbook.sheets.map(\.name).joined(separator: ", ")).")
                }
            }
            let engine = FormulaEngine()

            if edits.isEmpty {
                engine.recalculateAll(workbook)
                var structured = try SheetReader(workbook: workbook, engine: engine).read(
                    sheet: index, range: rangeText, header: header, formulas: formulas, maxCells: maxCells)
                structured["path"] = .string(url.path)
                let shown = structured["values"]?.array?.count ?? structured["records"]?.array?.count ?? 0
                let text = "\(workbook.sheets[index].name) \(structured["range"]?.string ?? ""): \(shown) rows"
                return done(structured, text: text, start: start)
            }

            // Edit a copy.
            let destination = exists ? try copyDestination(output, for: url, suffix: " edited", context: context) : url
            if !exists { _ = try context.policy.check(url.path, .write) }
            guard let outFormat = SpreadsheetFormat(fileExtension: destination.pathExtension), !outFormat.isReadOnly else {
                throw ConvertError(
                    .unsupportedPair, "Folio writes edited spreadsheets as xlsx, ods, csv or tsv, not “.\(destination.pathExtension)”.",
                    hint: "Pass output ending in .xlsx.")
            }
            var written: [String] = []
            func put(_ rows: [[String]], at origin: CellRef, sheet target: Int) {
                for (r, row) in rows.enumerated() {
                    for (c, input) in row.enumerated() {
                        let ref = origin.offset(rows: r, cols: c)
                        workbook.sheets[target].setInput(input, at: ref)
                        if written.count < 500 {
                            written.append(workbook.sheets.count > 1 ? "\(workbook.sheets[target].name)!\(ref.a1)" : ref.a1)
                        }
                    }
                }
            }
            for block in edits.blocks {
                var target = index
                if let name = block.sheet {
                    target = workbook.index(ofSheetNamed: name) ?? workbook.addSheet(named: name)
                }
                put(block.rows, at: block.at, sheet: target)
            }
            if !edits.append.isEmpty {
                put(edits.append, at: CellRef(row: workbook.sheets[index].maxRow + 1, col: 0), sheet: index)
            }
            engine.recalculateAll(workbook)
            workbook.activeSheetIndex = index  // csv and tsv write the active sheet
            let reader = SheetReader(workbook: workbook, engine: engine)
            var values: [String: JSONValue] = [:]
            for key in written {
                let (name, a1) = SheetEdits.split(key)
                guard let ref = CellRef(a1: a1) else { continue }
                values[key] = reader.json(sheet: name.flatMap(workbook.index(ofSheetNamed:)) ?? index, ref)
            }
            try writeNew(try outFormat.write(workbook, values: engine.values), to: destination)
            var structured: [String: JSONValue] = [
                "path": .string(url.path), "output": .string(destination.path), "written": .object(values),
                "cells_written": .int(Int64(edits.blocks.reduce(0) { $0 + $1.rows.joined().count } + edits.append.joined().count)),
                "formula_errors": .array(reader.formulaErrors(limit: 50)), "sheets": reader.sheetList(),
            ]
            if outFormat.isPlainText, workbook.sheets.count > 1 {
                structured["warnings"] = [.string("CSV and TSV hold one sheet: only “\(workbook.sheets[index].name)” was written.")]
            }
            return done(structured, text: "Wrote \(destination.path)", start: start)
        } catch {
            return .failure(Engine.wrap(error))
        }
    }
}

/// Turns a computed workbook into JSON.
nonisolated struct SheetReader {
    let workbook: Workbook
    let engine: FormulaEngine

    func value(sheet index: Int, _ ref: CellRef) -> CellValue {
        let sheet = workbook.sheets[index]
        let input = sheet[ref]
        if input.hasPrefix("=") { return engine.value(sheetID: sheet.id, cell: ref) ?? .empty }
        return CellValue.literal(input)
    }

    func json(sheet index: Int, _ ref: CellRef) -> JSONValue {
        switch value(sheet: index, ref) {
        case .empty: return .null
        case .text(let s): return .string(s)
        case .bool(let b): return .bool(b)
        case .error(let e): return .string(e.rawValue)
        case .number(let n):
            if workbook.sheets[index].style(at: ref).numberFormat == .date, let date = Self.iso(n) { return .string(date) }
            if n.rounded() == n, abs(n) < 9e15 { return .int(Int64(n)) }
            return .double(n)
        }
    }

    /// A date serial as "2026-03-14", or "2026-03-14T09:30:00" when it has a time.
    static func iso(_ serial: Double) -> String? {
        guard let day = DateSerial.components(serial) else { return nil }
        let date = String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
        let seconds = Int(((serial - serial.rounded(.down)) * 86_400).rounded())
        guard seconds > 0, seconds < 86_400 else { return date }
        return date + String(format: "T%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    func sheetList() -> JSONValue {
        .array(
            workbook.sheets.map { sheet in
                [
                    "name": .string(sheet.name), "rows": .int(Int64(sheet.maxRow + 1)), "cols": .int(Int64(sheet.maxCol + 1)),
                    "used_range": sheet.usedRange.map { .string(CellRange(CellRef(row: 0, col: 0), $0.end).a1) } ?? .null,
                ]
            })
    }

    func formulaErrors(limit: Int) -> [JSONValue] {
        var out: [JSONValue] = []
        for (i, sheet) in workbook.sheets.enumerated() {
            for (ref, input) in sheet.cells.sorted(by: { $0.key < $1.key }) where input.hasPrefix("=") {
                guard case .error(let e) = value(sheet: i, ref) else { continue }
                out.append(["cell": .string("\(sheet.name)!\(ref.a1)"), "formula": .string(input), "error": .string(e.rawValue)])
                if out.count >= limit { return out }
            }
        }
        return out
    }

    /// "A1:C9", "B:D" or "3:7", clamped to the data.
    func range(_ text: String?, sheet: Sheet) throws -> CellRange? {
        let last = CellRef(row: max(sheet.maxRow, 0), col: max(sheet.maxCol, 0))
        guard let text, !text.isEmpty else { return sheet.usedRange.map { CellRange(CellRef(row: 0, col: 0), $0.end) } }
        if let parsed = CellRange(a1: text) { return parsed }
        let parts = text.split(separator: ":").map(String.init)
        if parts.count == 2, let a = CellRef.columnIndex(parts[0]), let b = CellRef.columnIndex(parts[1]) {
            return CellRange(CellRef(row: 0, col: a), CellRef(row: last.row, col: b))
        }
        if parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]), a >= 1, b >= 1 {
            return CellRange(CellRef(row: a - 1, col: 0), CellRef(row: b - 1, col: last.col))
        }
        throw ConvertError(.unsupportedInput, "“\(text)” isn't a range like A1:D20, B:D or 3:7.")
    }

    func read(sheet index: Int, range rangeText: String?, header: Bool, formulas: Bool, maxCells: Int) throws -> [String: JSONValue] {
        let sheet = workbook.sheets[index]
        var result: [String: JSONValue] = ["sheets": sheetList(), "sheet": .string(sheet.name), "truncated": false]
        guard var range = try range(rangeText, sheet: sheet) else {
            result["range"] = ""
            result[header ? "records" : "values"] = []
            return result
        }
        // Never walk past the data: "A:Z" on a 10-row sheet reads 10 rows.
        range = CellRange(range.start, CellRef(row: min(range.end.row, max(sheet.maxRow, range.start.row)), col: range.end.col))
        let width = range.colCount
        let rowLimit = max(1, maxCells / max(width, 1))
        var rows = Array(range.rows)
        if rows.count > rowLimit + (header ? 1 : 0) {
            rows = Array(rows.prefix(rowLimit + (header ? 1 : 0)))
            result["truncated"] = true
            result["next_range"] = .string(
                CellRange(CellRef(row: rows.last! + 1, col: range.start.col), range.end).a1)
        }
        result["range"] = .string(
            CellRange(CellRef(row: rows.first!, col: range.start.col), CellRef(row: rows.last!, col: range.end.col)).a1)
        let grid = rows.map { r in range.cols.map { json(sheet: index, CellRef(row: r, col: $0)) } }
        if header, let names = grid.first {
            let columns = names.enumerated().map { i, v in
                v.string ?? v.int.map(String.init) ?? CellRef.columnName(range.start.col + i)
            }
            result["columns"] = .array(columns.map { .string($0) })
            result["records"] = .array(
                grid.dropFirst().map { row in .object(Dictionary(zip(columns, row), uniquingKeysWith: { a, _ in a })) })
        } else {
            result["values"] = .array(grid.map { .array($0) })
        }
        if formulas {
            var map: [String: JSONValue] = [:]
            for r in rows {
                for c in range.cols where sheet[CellRef(row: r, col: c)].hasPrefix("=") {
                    map[CellRef(row: r, col: c).a1] = .string(sheet[CellRef(row: r, col: c)])
                }
            }
            result["formulas"] = .object(map)
        }
        return result
    }
}
