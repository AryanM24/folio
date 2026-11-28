import Foundation

/// Helpers for codecs that turn records (database rows, events, contacts, track points) into sheets.
public nonisolated enum TableSheet {
    /// The cell input that shows exactly `s` as text: strings that would read as a number, boolean, error or
    /// formula get the apostrophe that keeps them text.
    public static func text(_ s: String) -> String {
        if s.isEmpty || !(s.hasPrefix("=") || s.hasPrefix("'") || CellValue.literal(s) != .text(s)) { return s }
        return "'" + s
    }

    /// Untrusted text (OCR, scraped tables) made safe to open in Excel or Numbers: a leading `=`, `+`,
    /// `-`, `@`, tab or CR gets an apostrophe, so it can't run as a formula (CSV injection). Plain
    /// numbers such as "-12.5" or "+3" are left alone so amounts stay numbers. In a cell input the
    /// apostrophe marks text; in a CSV it is written literally, which is what spreadsheet apps expect.
    ///
    /// The rule: text must never become a formula on the way out. So every CSV or TSV that Folio
    /// *converts* (from vCard, ICS, SQLite, xls/xlsx/ods, GPX and the like, or another CSV, through
    /// the engine, the agent tools or the Convert Spreadsheet tool) has its text values defused;
    /// formulas the source already held stay formulas. xlsx and ods store text as typed strings,
    /// which apps never evaluate, and importers mark `=` text with an apostrophe (`text(_:)`), so
    /// they need nothing more. A spreadsheet the person edited and saves from the sheet editor keeps
    /// exactly what they typed: `SpreadsheetFormat.write` defuses only when asked.
    public static func defused(_ s: String) -> String {
        guard let first = s.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first) else { return s }
        if first != "=", first != "@", s.wholeMatch(of: /[+-]\d+([.,]\d+)*/) != nil { return s }
        return "'" + s
    }

    public static func number(_ n: Double) -> String { n.isFinite ? CellValue.plainNumberText(n) : text(String(n)) }

    /// A sheet from rows of cell inputs; row 0 is usually the header.
    public static func sheet(id: Int, name: String, rows: [[String]], styles: [CellRef: CellStyle] = [:]) -> Sheet {
        var cells: [CellRef: String] = [:]
        for (r, row) in rows.enumerated() {
            for (c, input) in row.enumerated() where !input.isEmpty { cells[CellRef(row: r, col: c)] = input }
        }
        var sheet = Sheet(id: id, name: name)
        sheet.replaceAll(cells: cells, styles: styles)
        return sheet
    }

    /// A sheet name that's unique (ignoring case), non-empty and at most 31 characters, as Excel requires.
    public static func uniqueName(_ name: String, in used: inout Set<String>) -> String {
        var base = String(name.filter { !"[]:*?/\\".contains($0) }.prefix(31)).trimmingCharacters(in: .whitespaces)
        if base.isEmpty { base = "Sheet" }
        var candidate = base
        var n = 2
        while used.contains(candidate.lowercased()) {
            let suffix = " \(n)"
            candidate = String(base.prefix(31 - suffix.count)) + suffix
            n += 1
        }
        used.insert(candidate.lowercased())
        return candidate
    }
}
