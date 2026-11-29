public import Foundation

/// Writes the table builder's grid as clean LaTeX: one row per line, columns aligned with
/// spaces, booktabs rules by default, numbers right-aligned when a column is all numbers.
public nonisolated enum TeXTable {
    public enum Alignment: String, CaseIterable, Sendable { case left = "l", center = "c", right = "r" }

    public struct Spec: Sendable, Equatable {
        public var cells: [[String]]
        public var alignments: [Alignment]
        public var header = true
        public var booktabs = true
        public var caption = ""
        public var label = ""
        public var floating = true
        public init(rows: Int, columns: Int) {
            cells = Array(repeating: Array(repeating: "", count: columns), count: rows)
            alignments = Array(repeating: .left, count: columns)
        }
    }

    public static func latex(_ spec: Spec) -> String {
        let columns = spec.alignments.count
        let escaped = spec.cells.map { row in (0..<columns).map { escape(row.indices.contains($0) ? row[$0] : "") } }
        // Pad each column to its widest cell, so the source reads like the table.
        let widths = (0..<columns).map { c in escaped.map { $0[c].count }.max() ?? 0 }
        func line(_ row: [String]) -> String {
            row.enumerated().map { c, cell in
                c == columns - 1 ? cell : cell.padding(toLength: widths[c], withPad: " ", startingAt: 0)
            }.joined(separator: " & ") + " \\\\"
        }
        let (top, mid, bottom) = spec.booktabs ? ("\\toprule", "\\midrule", "\\bottomrule") : ("\\hline", "\\hline", "\\hline")
        var body: [String] = [top]
        for (r, row) in escaped.enumerated() {
            body.append(line(row))
            if r == 0, spec.header, escaped.count > 1 { body.append(mid) }
        }
        body.append(bottom)
        let indent = spec.floating ? "    " : "  "
        let tabular = ["\\begin{tabular}{\(spec.alignments.map(\.rawValue).joined())}"] + body.map { indent + $0 } + ["\\end{tabular}"]
        guard spec.floating else { return tabular.joined(separator: "\n") + "\n" }
        var out = ["\\begin{table}[htbp]", "  \\centering"]
        if !spec.caption.isEmpty { out.append("  \\caption{\(spec.caption)}") }
        if !spec.label.isEmpty { out.append("  \\label{\(spec.label)}") }
        out += tabular.map { "  " + $0 }
        out.append("\\end{table}")
        return out.joined(separator: "\n") + "\n"
    }

    /// `&`, `%` and `#` would break the row; everything else stays as typed (math is allowed).
    static func escape(_ cell: String) -> String {
        var out = ""
        var previous: Character?
        for ch in cell.trimmingCharacters(in: .whitespaces) {
            if "&%#".contains(ch), previous != "\\" { out.append("\\") }
            out.append(ch)
            previous = ch
        }
        return out
    }

    /// A column of numbers reads best right-aligned.
    public static func suggestedAlignment(_ column: [String]) -> Alignment {
        let values = column.dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !values.isEmpty else { return .left }
        let numeric = values.allSatisfy {
            Double($0.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "%", with: "")) != nil
        }
        return numeric ? .right : .left
    }
}
