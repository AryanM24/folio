import FolioCode
import FolioKit
import SwiftUI
import UniformTypeIdentifiers

/// A visual equation editor: type LaTeX or tap symbols, see it typeset as you go, insert
/// clean LaTeX. Opened on math under the caret, it edits that math in place.
struct EquationEditor: View {
    let controller: LaTeXController
    let initial: (range: NSRange, latex: String)?
    var startWithImage = false

    @State private var latex = ""
    @State private var display = true
    @State private var group = SymbolGroup.structures
    @State private var reading = false
    @State private var ocrNote: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    init(controller: LaTeXController, initial: (range: NSRange, latex: String)?, startWithImage: Bool = false) {
        self.controller = controller
        self.initial = initial
        self.startWithImage = startWithImage
        _latex = State(initialValue: initial?.latex.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(initial == nil ? "Insert Equation" : "Edit Equation")
                    .font(.system(size: 15, weight: .medium))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    Task { await readImage() }
                } label: {
                    Label(reading ? "Reading…" : "From Screenshot", systemImage: "text.viewfinder")
                }
                .buttonStyle(.hero(.tertiary, size: .sm))
                .disabled(reading)
                .help("Paste or choose a picture of an equation; Folio reads it on this Mac")
            }

            preview

            if let ocrNote {
                Text(ocrNote)
                    .font(.system(size: 12))
                    .foregroundStyle(Hero.muted)
            }

            TextEditor(text: $latex)
                .font(.system(size: 14, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 76)
                .background(Hero.field, in: .rect(cornerRadius: Hero.Radius.xl))
                .overlay(RoundedRectangle(cornerRadius: Hero.Radius.xl).strokeBorder(Hero.border))
                .accessibilityLabel("Equation source")

            palette

            HStack {
                Picker("Style", selection: $display) {
                    Text("Display").tag(true)
                    Text("Inline").tag(false)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .help("Display math sits on its own line; inline math flows with the text")
                .disabled(initial != nil)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(.hero(.tertiary))
                    .keyboardShortcut(.cancelAction)
                Button(initial == nil ? "Insert" : "Update") { commit() }
                    .buttonStyle(.hero(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 600)
        .task { if startWithImage { await readImage() } }
    }

    private var preview: some View {
        let source = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        var options = MathRender.Options()
        options.fontSize = 26
        options.display = display
        options.color = scheme == .dark ? .white : .black
        return ZStack {
            // The page: white paper in both appearances, like the PDF.
            RoundedRectangle(cornerRadius: Hero.Radius.xl).fill(scheme == .dark ? Color(white: 0.12) : .white)
            if source.isEmpty {
                Text("Type LaTeX below, or pick a symbol")
                    .font(.system(size: 13))
                    .foregroundStyle(Hero.muted)
            } else {
                let image = MathRender.image(source, options: options)
                ScrollView(.horizontal) {
                    Image(nsImage: image)
                        .padding(.horizontal, 20)
                        .frame(minWidth: 552)
                }
                .scrollIndicators(.automatic)
                .accessibilityElement()
                .accessibilityLabel(image.accessibilityDescription ?? "Equation")
            }
        }
        .frame(height: 132)
        .overlay(RoundedRectangle(cornerRadius: Hero.Radius.xl).strokeBorder(Hero.border))
    }

    private var palette: some View {
        VStack(alignment: .leading, spacing: 8) {
            HeroTabs(SymbolGroup.allCases.map { ($0, $0.title, nil) }, selection: $group)
                .accessibilityLabel("Symbol group")
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(44), spacing: 4), count: 12), spacing: 4) {
                ForEach(group.items, id: \.latex) { item in
                    Button {
                        insertSymbol(item.latex)
                    } label: {
                        Image(nsImage: symbolImage(item))
                            .frame(width: 44, height: 36)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
                    .help(item.latex)
                    .accessibilityLabel(item.name)
                }
            }
        }
    }

    private func symbolImage(_ item: SymbolItem) -> NSImage {
        var options = MathRender.Options()
        options.fontSize = 16
        options.display = false
        options.padding = 0
        options.color = scheme == .dark ? .white : .black
        // One size for every symbol; only the big structures shrink to fit the 40×28 cell.
        let natural = MathRender.layout(item.preview, options: options).size
        options.fontSize *= min(1, 40 / max(natural.width, 1), 28 / max(natural.height, 1))
        return MathRender.image(item.preview, options: options)
    }

    private func insertSymbol(_ snippet: String) {
        let expanded = TeXCatalog.expand(snippet)
        let needsSpace = latex.last.map { $0.isLetter } == true && expanded.text.first == "\\"
        latex += (needsSpace ? " " : "") + expanded.text
    }

    private func commit() {
        let body = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let textView = controller.textView else { return }
        if let initial {
            textView.replace(initial.range, with: body, action: "Edit Equation")
        } else {
            // Plain text, not a snippet: `$2` in math must stay as typed.
            textView.window?.makeFirstResponder(textView)
            textView.replace(textView.selectedRange(), with: display ? "\\[\n  \(body)\n\\]\n" : "$\(body)$", action: "Insert Equation")
        }
        dismiss()
    }

    private func readImage() async {
        var image = NSImage(pasteboard: .general)
        if image == nil {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image]
            panel.message = "Choose a picture of an equation"
            if panel.runModal() == .OK, let url = panel.url { image = NSImage(contentsOf: url) }
        }
        guard let image else { return }
        reading = true
        defer { reading = false }
        do {
            let recognized = try await MathOCR.recognize(image)
            if recognized.isEmpty {
                ocrNote = "No text was found in that picture"
            } else {
                latex = recognized
                ocrNote = "Read on this Mac. Check it against the preview: fractions and matrices may need fixing"
            }
        } catch {
            ocrNote = "The picture couldn’t be read"
        }
    }
}

struct SymbolItem {
    var latex: String
    var name: String
    /// What the button shows (snippets render with sample arguments).
    var preview: String
}

enum SymbolGroup: CaseIterable, Hashable {
    case structures, greek, operators, relations, arrows

    var title: String {
        switch self {
        case .structures: "Structures"
        case .greek: "Greek"
        case .operators: "Operators"
        case .relations: "Relations"
        case .arrows: "Arrows"
        }
    }

    var items: [SymbolItem] {
        func s(_ latex: String, _ name: String, _ preview: String? = nil) -> SymbolItem {
            SymbolItem(latex: latex, name: name, preview: preview ?? latex)
        }
        switch self {
        case .structures:
            return [
                s("\\frac{${1:a}}{${2:b}}", "Fraction", "\\dfrac{a}{b}"), s("^{${1:2}}", "Superscript", "x^{2}"),
                s("_{${1:i}}", "Subscript", "x_{i}"),
                s("\\sqrt{${1:x}}", "Square root", "\\sqrt{x}"), s("\\sqrt[${1:n}]{${2:x}}", "Nth root", "\\sqrt[n]{x}"),
                s("\\sum_{${1:i=1}}^{${2:n}}", "Sum", "\\sum"), s("\\prod_{${1:i=1}}^{${2:n}}", "Product", "\\prod"),
                s("\\int_{${1:a}}^{${2:b}}", "Integral", "\\int"), s("\\lim_{${1:x \\to 0}}", "Limit", "\\lim"),
                s("\\left( ${1:x} \\right)", "Parentheses", "\\left( x \\right)"),
                s("\\binom{${1:n}}{${2:k}}", "Binomial", "\\binom{n}{k}"),
                s("\\begin{pmatrix} ${1:a} & b \\\\ c & d \\end{pmatrix}", "Matrix", "\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}"),
                s("\\begin{cases} ${1:x} & x > 0 \\\\ 0 & \\text{otherwise} \\end{cases}", "Cases", "\\begin{cases} a \\\\ b \\end{cases}"),
                s("\\hat{${1:x}}", "Hat", "\\hat{x}"), s("\\bar{${1:x}}", "Bar", "\\bar{x}"), s("\\vec{${1:v}}", "Vector", "\\vec{v}"),
                s("\\dot{${1:x}}", "Dot", "\\dot{x}"), s("\\mathbb{${1:R}}", "Blackboard bold", "\\mathbb{R}"),
                s("\\mathcal{${1:L}}", "Calligraphic", "\\mathcal{L}"), s("\\text{${1:text}}", "Text", "\\text{ab}"),
                s("\\infty", "Infinity"), s("\\partial", "Partial"), s("\\nabla", "Nabla"), s("\\ldots", "Dots"),
            ]
        case .greek:
            return [
                "alpha", "beta", "gamma", "delta", "epsilon", "varepsilon", "zeta", "eta", "theta", "iota", "kappa", "lambda", "mu", "nu",
                "xi", "pi", "rho", "sigma", "tau", "upsilon", "phi", "varphi", "chi", "psi", "omega", "Gamma", "Delta", "Theta", "Lambda",
                "Xi",
                "Pi", "Sigma", "Phi", "Psi", "Omega",
            ]
            .map { s("\\" + $0, $0) }
        case .operators:
            return [
                s("+", "Plus"), s("-", "Minus"), s("\\pm", "Plus or minus"), s("\\mp", "Minus or plus"), s("\\times", "Times"),
                s("\\div", "Divide"), s("\\cdot", "Dot"), s("\\ast", "Asterisk"), s("\\circ", "Compose"), s("\\cup", "Union"),
                s("\\cap", "Intersection"), s("\\setminus", "Set minus"), s("\\wedge", "And"), s("\\vee", "Or"), s("\\oplus", "Direct sum"),
                s("\\otimes", "Tensor product"), s("\\neg", "Not"), s("\\forall", "For all"), s("\\exists", "Exists"),
                s("\\emptyset", "Empty set"), s("\\sin", "Sine"), s("\\cos", "Cosine"), s("\\log", "Log"), s("\\exp", "Exponential"),
            ]
        case .relations:
            return [
                s("=", "Equals"), s("\\neq", "Not equal"), s("<", "Less than"), s(">", "Greater than"), s("\\leq", "Less or equal"),
                s("\\geq", "Greater or equal"), s("\\approx", "Approximately"), s("\\equiv", "Equivalent"), s("\\sim", "Similar"),
                s("\\simeq", "Similar or equal"), s("\\cong", "Congruent"), s("\\propto", "Proportional"), s("\\ll", "Much less"),
                s("\\gg", "Much greater"), s("\\in", "Element of"), s("\\notin", "Not element of"), s("\\subset", "Subset"),
                s("\\subseteq", "Subset or equal"), s("\\supset", "Superset"), s("\\perp", "Perpendicular"), s("\\parallel", "Parallel"),
                s("\\mid", "Divides"),
            ]
        case .arrows:
            return [
                s("\\to", "To"), s("\\leftarrow", "Left arrow"), s("\\leftrightarrow", "Both ways"), s("\\Rightarrow", "Implies"),
                s("\\Leftarrow", "Implied by"), s("\\Leftrightarrow", "If and only if"), s("\\mapsto", "Maps to"),
                s("\\longrightarrow", "Long arrow"), s("\\uparrow", "Up"), s("\\downarrow", "Down"),
            ]
        }
    }
}
