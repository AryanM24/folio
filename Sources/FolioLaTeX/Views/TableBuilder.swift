import FolioKit
import SwiftUI

/// Build a table in a grid; Folio writes the tabular with rules, alignment and a caption.
struct TableBuilder: View {
    let controller: LaTeXController
    @State private var spec: TeXTable.Spec = {
        var spec = TeXTable.Spec(rows: 3, columns: 3)
        spec.cells[0] = ["Item", "Quantity", "Price"]
        return spec
    }()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Insert Table").font(.system(size: 15, weight: .medium)).accessibilityAddTraits(.isHeader)
                Spacer()
                Stepper("Rows \(spec.cells.count)", value: rows, in: 1...40).fixedSize()
                Stepper("Columns \(spec.alignments.count)", value: columns, in: 1...12).fixedSize()
            }
            .font(.system(size: 13))

            ScrollView([.horizontal, .vertical]) {
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow {
                        ForEach(spec.alignments.indices, id: \.self) { c in
                            Picker("Column \(c + 1) alignment", selection: $spec.alignments[c]) {
                                Image(systemName: "text.alignleft").tag(TeXTable.Alignment.left)
                                Image(systemName: "text.aligncenter").tag(TeXTable.Alignment.center)
                                Image(systemName: "text.alignright").tag(TeXTable.Alignment.right)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 120)
                        }
                    }
                    ForEach(spec.cells.indices, id: \.self) { r in
                        GridRow {
                            ForEach(spec.alignments.indices, id: \.self) { c in
                                TextField(r == 0 && spec.header ? "Heading" : "", text: $spec.cells[r][c])
                                    .textFieldStyle(.hero)
                                    .font(.system(size: 13, weight: r == 0 && spec.header ? .medium : .regular))
                                    .frame(width: 120)
                                    .accessibilityLabel("Row \(r + 1), column \(c + 1)")
                                    .onSubmit { autoAlign(c) }
                            }
                        }
                    }
                }
                .padding(2)
            }
            .frame(maxHeight: 260)

            HStack(spacing: 16) {
                Toggle("First row is a header", isOn: $spec.header)
                Toggle("Book-style rules", isOn: $spec.booktabs)
                    .help("\\toprule, \\midrule and \\bottomrule from booktabs, instead of \\hline")
                Toggle("Floating table", isOn: $spec.floating)
                    .help("A table environment with a caption, placed by LaTeX")
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 13))

            if spec.floating {
                HStack(spacing: 8) {
                    TextField("Caption", text: $spec.caption).textFieldStyle(.hero)
                    TextField("Label, e.g. tab:results", text: $spec.label).textFieldStyle(.hero).frame(width: 200)
                }
            }

            ScrollView {
                Text(TeXTable.latex(spec))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Hero.muted)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(height: 200)
            .background(Hero.surfaceSecondary, in: .rect(cornerRadius: Hero.Radius.xl))
                .accessibilityLabel("Generated LaTeX")

            HStack {
                if spec.booktabs, !controller.structure.packages.contains("booktabs") {
                    Text("Adds \\usepackage{booktabs}")
                        .font(.system(size: 12))
                        .foregroundStyle(Hero.muted)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(.hero(.tertiary))
                    .keyboardShortcut(.cancelAction)
                Button("Insert") { insert() }
                    .buttonStyle(.hero(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 640)
    }

    private var rows: Binding<Int> {
        Binding(get: { spec.cells.count }) { count in
            let columns = spec.alignments.count
            while spec.cells.count < count { spec.cells.append(Array(repeating: "", count: columns)) }
            if spec.cells.count > count { spec.cells.removeLast(spec.cells.count - count) }
        }
    }

    private var columns: Binding<Int> {
        Binding(get: { spec.alignments.count }) { count in
            while spec.alignments.count < count { spec.alignments.append(.left) }
            if spec.alignments.count > count { spec.alignments.removeLast(spec.alignments.count - count) }
            for r in spec.cells.indices {
                while spec.cells[r].count < count { spec.cells[r].append("") }
                if spec.cells[r].count > count { spec.cells[r].removeLast(spec.cells[r].count - count) }
            }
        }
    }

    private func autoAlign(_ column: Int) {
        spec.alignments[column] = TeXTable.suggestedAlignment(spec.cells.map { $0[column] })
    }

    private func insert() {
        if spec.booktabs, !controller.structure.packages.contains("booktabs") {
            controller.applyFix(TeXDiagnostic(severity: .warning, file: nil, line: nil, message: "", raw: "", fix: .addPackage("booktabs")))
        }
        controller.insert(TeXTable.latex(spec), action: "Insert Table")
        dismiss()
    }
}
