import Foundation

/// Helpers for codecs that turn records (database rows, events, contacts, track points) into sheets.
public nonisolated enum TableSheet {
    /// The cell input that shows exactly `s` as text: strings that would read as a number, boolean, error or
    /// formula get the apostrophe that keeps them text.
    public static func text(_ s: String) -> String {
        if s.isEmpty || !(s.hasPrefix("=") || s.hasPrefix("'") || CellValue.literal(s) != .text(s)) { return s }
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
