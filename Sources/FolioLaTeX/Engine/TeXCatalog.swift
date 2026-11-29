public import Foundation

/// Built-in knowledge about common LaTeX commands and environments: what they insert, what
/// they mean, and which package provides them (so an "undefined command" can offer to add it).
public nonisolated enum TeXCatalog {
    public struct Command: Sendable, Equatable {
        public var name: String
        /// Inserted after the backslash. `${1:text}` is a placeholder (the first is selected), `$0` the caret.
        public var snippet: String
        public var detail: String
        public var package: String?
        public var math: Bool
    }

    public struct Environment: Sendable, Equatable {
        public var name: String
        /// The body between `\begin{name}` and `\end{name}`, same placeholder syntax.
        public var body: String
        public var argument: String
        public var detail: String
        public var package: String?
    }

    private static func c(
        _ name: String, _ snippet: String? = nil, _ detail: String, package: String? = nil, math: Bool = false
    )
        -> Command
    {
        Command(name: name, snippet: snippet ?? name, detail: detail, package: package, math: math)
    }

    public static let commands: [Command] = [
        // Structure
        c("section", "section{${1:Title}}$0", "Section heading"),
        c("subsection", "subsection{${1:Title}}$0", "Subsection heading"),
        c("subsubsection", "subsubsection{${1:Title}}$0", "Third-level heading"),
        c("chapter", "chapter{${1:Title}}$0", "Chapter heading (report, book)"),
        c("paragraph", "paragraph{${1:Title}}$0", "Run-in paragraph heading"),
        c("part", "part{${1:Title}}$0", "Part heading"),
        c("title", "title{${1:Title}}$0", "Document title"),
        c("author", "author{${1:Name}}$0", "Document author"),
        c("date", "date{${1:\\today}}$0", "Document date"),
        c("maketitle", nil, "Print the title block"),
        c("tableofcontents", nil, "Table of contents"),
        c("listoffigures", nil, "List of figures"),
        c("listoftables", nil, "List of tables"),
        c("appendix", nil, "Start the appendices"),
        c("label", "label{${1:key}}$0", "Name this place for \\ref"),
        c("ref", "ref{${1:key}}$0", "Number of a label"),
        c("eqref", "eqref{${1:key}}$0", "Equation number in parentheses", package: "amsmath"),
        c("pageref", "pageref{${1:key}}$0", "Page of a label"),
        c("autoref", "autoref{${1:key}}$0", "“Figure 3”, “Section 2”…", package: "hyperref"),
        c("cref", "cref{${1:key}}$0", "Clever reference", package: "cleveref"),
        c("cite", "cite{${1:key}}$0", "Citation"),
        c("citep", "citep{${1:key}}$0", "Parenthetical citation", package: "natbib"),
        c("citet", "citet{${1:key}}$0", "Textual citation", package: "natbib"),
        c("parencite", "parencite{${1:key}}$0", "Parenthetical citation", package: "biblatex"),
        c("textcite", "textcite{${1:key}}$0", "Textual citation", package: "biblatex"),
        c("footnote", "footnote{${1:text}}$0", "Footnote"),
        c("input", "input{${1:file}}$0", "Include another .tex file here"),
        c("include", "include{${1:file}}$0", "Include a chapter on a new page"),
        c("usepackage", "usepackage{${1:package}}$0", "Load a package"),
        c("documentclass", "documentclass{${1:article}}$0", "Document class"),
        c("bibliography", "bibliography{${1:references}}$0", "BibTeX database"),
        c("bibliographystyle", "bibliographystyle{${1:plain}}$0", "BibTeX style"),
        c("addbibresource", "addbibresource{${1:references.bib}}$0", "biblatex database", package: "biblatex"),
        c("printbibliography", nil, "Print the bibliography", package: "biblatex"),
        c("newcommand", "newcommand{\\${1:name}}{${2:definition}}$0", "Define a command"),
        c("item", "item $0", "List item"),
        c("caption", "caption{${1:Caption}}$0", "Figure or table caption"),
        c("centering", nil, "Center the rest of this group"),
        c("includegraphics", "includegraphics[width=${1:\\linewidth}]{${2:file}}$0", "Insert an image", package: "graphicx"),
        c("url", "url{${1:https://}}$0", "Web address", package: "url"),
        c("href", "href{${1:https://}}{${2:text}}$0", "Link with text", package: "hyperref"),
        c("textcolor", "textcolor{${1:red}}{${2:text}}$0", "Colored text", package: "xcolor"),
        c("toprule", nil, "Table top rule", package: "booktabs"),
        c("midrule", nil, "Table middle rule", package: "booktabs"),
        c("bottomrule", nil, "Table bottom rule", package: "booktabs"),
        c("hline", nil, "Horizontal table line"),
        c("multicolumn", "multicolumn{${1:2}}{${2:c}}{${3:text}}$0", "Cell spanning columns"),
        c("SI", "SI{${1:9.81}}{${2:\\metre\\per\\second\\squared}}$0", "Number with unit", package: "siunitx"),
        c("si", "si{${1:\\metre}}$0", "Unit", package: "siunitx"),
        c("qty", "qty{${1:9.81}}{${2:\\metre}}$0", "Quantity with unit", package: "siunitx"),
        c("lstinline", "lstinline|${1:code}|$0", "Inline code", package: "listings"),
        // Text
        c("textbf", "textbf{${1:text}}$0", "Bold"),
        c("textit", "textit{${1:text}}$0", "Italic"),
        c("emph", "emph{${1:text}}$0", "Emphasis"),
        c("underline", "underline{${1:text}}$0", "Underline"),
        c("texttt", "texttt{${1:text}}$0", "Monospace"),
        c("textsc", "textsc{${1:text}}$0", "Small caps"),
        c("textsuperscript", "textsuperscript{${1:text}}$0", "Superscript text"),
        c("today", nil, "Today’s date"),
        c("newpage", nil, "Start a new page"),
        c("clearpage", nil, "New page, flushing figures"),
        c("vspace", "vspace{${1:1em}}$0", "Vertical space"),
        c("hspace", "hspace{${1:1em}}$0", "Horizontal space"),
        c("noindent", nil, "No paragraph indent"),
        c("LaTeX", nil, "The LaTeX logo"),
        c("ldots", nil, "Ellipsis …"),
        // Math
        c("frac", "frac{${1:a}}{${2:b}}$0", "Fraction", math: true),
        c("dfrac", "dfrac{${1:a}}{${2:b}}$0", "Display-size fraction", package: "amsmath", math: true),
        c("sqrt", "sqrt{${1:x}}$0", "Square root", math: true),
        c("sum", "sum_{${1:i=1}}^{${2:n}}$0", "Sum", math: true),
        c("prod", "prod_{${1:i=1}}^{${2:n}}$0", "Product", math: true),
        c("int", "int_{${1:a}}^{${2:b}}$0", "Integral", math: true),
        c("iint", nil, "Double integral", package: "amsmath", math: true),
        c("oint", nil, "Contour integral", math: true),
        c("lim", "lim_{${1:x \\to \\infty}}$0", "Limit", math: true),
        c("infty", nil, "Infinity ∞", math: true),
        c("partial", nil, "Partial ∂", math: true),
        c("nabla", nil, "Nabla ∇", math: true),
        c("cdot", nil, "Center dot ⋅", math: true),
        c("times", nil, "Times ×", math: true),
        c("div", nil, "Divide ÷", math: true),
        c("pm", nil, "Plus-minus ±", math: true),
        c("leq", nil, "Less or equal ≤", math: true),
        c("geq", nil, "Greater or equal ≥", math: true),
        c("neq", nil, "Not equal ≠", math: true),
        c("approx", nil, "Approximately ≈", math: true),
        c("equiv", nil, "Equivalent ≡", math: true),
        c("sim", nil, "Similar ∼", math: true),
        c("propto", nil, "Proportional ∝", math: true),
        c("in", nil, "Element of ∈", math: true),
        c("notin", nil, "Not an element ∉", math: true),
        c("subset", nil, "Subset ⊂", math: true),
        c("subseteq", nil, "Subset or equal ⊆", math: true),
        c("cup", nil, "Union ∪", math: true),
        c("cap", nil, "Intersection ∩", math: true),
        c("emptyset", nil, "Empty set ∅", math: true),
        c("forall", nil, "For all ∀", math: true),
        c("exists", nil, "Exists ∃", math: true),
        c("to", nil, "Arrow →", math: true),
        c("rightarrow", nil, "Right arrow →", math: true),
        c("Rightarrow", nil, "Implies ⇒", math: true),
        c("Leftrightarrow", nil, "If and only if ⇔", math: true),
        c("mapsto", nil, "Maps to ↦", math: true),
        c("alpha", nil, "α", math: true), c("beta", nil, "β", math: true), c("gamma", nil, "γ", math: true),
        c("delta", nil, "δ", math: true), c("epsilon", nil, "ϵ", math: true), c("varepsilon", nil, "ε", math: true),
        c("zeta", nil, "ζ", math: true), c("eta", nil, "η", math: true), c("theta", nil, "θ", math: true),
        c("kappa", nil, "κ", math: true), c("lambda", nil, "λ", math: true), c("mu", nil, "μ", math: true),
        c("nu", nil, "ν", math: true), c("xi", nil, "ξ", math: true), c("pi", nil, "π", math: true),
        c("rho", nil, "ρ", math: true), c("sigma", nil, "σ", math: true), c("tau", nil, "τ", math: true),
        c("phi", nil, "ϕ", math: true), c("varphi", nil, "φ", math: true), c("chi", nil, "χ", math: true),
        c("psi", nil, "ψ", math: true), c("omega", nil, "ω", math: true),
        c("Gamma", nil, "Γ", math: true), c("Delta", nil, "Δ", math: true), c("Theta", nil, "Θ", math: true),
        c("Lambda", nil, "Λ", math: true), c("Pi", nil, "Π", math: true), c("Sigma", nil, "Σ", math: true),
        c("Phi", nil, "Φ", math: true), c("Psi", nil, "Ψ", math: true), c("Omega", nil, "Ω", math: true),
        c("mathbb", "mathbb{${1:R}}$0", "Blackboard bold ℝ", package: "amssymb", math: true),
        c("mathcal", "mathcal{${1:L}}$0", "Calligraphic 𝓛", math: true),
        c("mathbf", "mathbf{${1:x}}$0", "Bold math", math: true),
        c("mathrm", "mathrm{${1:d}}$0", "Upright math", math: true),
        c("text", "text{${1:words}}$0", "Text inside math", package: "amsmath", math: true),
        c("operatorname", "operatorname{${1:name}}$0", "Upright operator name", package: "amsmath", math: true),
        c("hat", "hat{${1:x}}$0", "Hat accent", math: true),
        c("bar", "bar{${1:x}}$0", "Bar accent", math: true),
        c("vec", "vec{${1:v}}$0", "Vector arrow", math: true),
        c("dot", "dot{${1:x}}$0", "Dot accent", math: true),
        c("tilde", "tilde{${1:x}}$0", "Tilde accent", math: true),
        c("overline", "overline{${1:x}}$0", "Line over", math: true),
        c("left", "left( $0 \\right)", "Auto-sized delimiters", math: true),
        c("binom", "binom{${1:n}}{${2:k}}$0", "Binomial", package: "amsmath", math: true),
        c("sin", nil, "Sine", math: true), c("cos", nil, "Cosine", math: true), c("tan", nil, "Tangent", math: true),
        c("log", nil, "Logarithm", math: true), c("ln", nil, "Natural log", math: true), c("exp", nil, "Exponential", math: true),
        c("max", nil, "Maximum", math: true), c("min", nil, "Minimum", math: true),
        c("quad", nil, "Wide space", math: true), c("qquad", nil, "Wider space", math: true),
        c("ldots", nil, "Low dots …", math: true), c("cdots", nil, "Center dots ⋯", math: true),
    ]

    public static let environments: [Environment] = [
        Environment(
            name: "equation", body: "${1:E = mc^2}\n\\label{eq:${2:name}}", argument: "", detail: "Numbered equation", package: nil),
        Environment(name: "equation*", body: "$1", argument: "", detail: "Unnumbered equation", package: "amsmath"),
        Environment(
            name: "align", body: "${1:a} &= ${2:b} \\\\\n  &= ${3:c}", argument: "", detail: "Aligned equations", package: "amsmath"),
        Environment(name: "align*", body: "${1:a} &= ${2:b}", argument: "", detail: "Aligned, unnumbered", package: "amsmath"),
        Environment(name: "gather", body: "$1", argument: "", detail: "Centered equations", package: "amsmath"),
        Environment(
            name: "cases", body: "${1:x} & \\text{if } ${2:x > 0} \\\\\n${3:0} & \\text{otherwise}", argument: "", detail: "Piecewise",
            package: "amsmath"),
        Environment(
            name: "pmatrix", body: "${1:a} & ${2:b} \\\\\n${3:c} & ${4:d}", argument: "", detail: "Matrix in ( )", package: "amsmath"),
        Environment(
            name: "bmatrix", body: "${1:a} & ${2:b} \\\\\n${3:c} & ${4:d}", argument: "", detail: "Matrix in [ ]", package: "amsmath"),
        Environment(name: "itemize", body: "\\item ${1:First}", argument: "", detail: "Bulleted list", package: nil),
        Environment(name: "enumerate", body: "\\item ${1:First}", argument: "", detail: "Numbered list", package: nil),
        Environment(name: "description", body: "\\item[${1:Term}] ${2:Definition}", argument: "", detail: "Definition list", package: nil),
        Environment(
            name: "figure",
            body: "\\centering\n\\includegraphics[width=0.8\\linewidth]{${1:file}}\n\\caption{${2:Caption}}\n\\label{fig:${3:name}}",
            argument: "[htbp]", detail: "Floating figure", package: "graphicx"),
        Environment(
            name: "table",
            body:
                "\\centering\n\\caption{${1:Caption}}\n\\label{tab:${2:name}}\n\\begin{tabular}{lr}\n\\toprule\n${3:Item} & ${4:Value} \\\\\n\\midrule\n & \\\\\n\\bottomrule\n\\end{tabular}",
            argument: "[htbp]", detail: "Floating table", package: "booktabs"),
        Environment(name: "tabular", body: "${1:a} & ${2:b} \\\\", argument: "{ll}", detail: "Table grid", package: nil),
        Environment(name: "center", body: "$1", argument: "", detail: "Centered block", package: nil),
        Environment(name: "quote", body: "$1", argument: "", detail: "Indented quotation", package: nil),
        Environment(name: "abstract", body: "$1", argument: "", detail: "Abstract", package: nil),
        Environment(name: "verbatim", body: "$1", argument: "", detail: "Text exactly as typed", package: nil),
        Environment(name: "lstlisting", body: "$1", argument: "[language=${2:Python}]", detail: "Code listing", package: "listings"),
        Environment(name: "minipage", body: "$1", argument: "{0.45\\linewidth}", detail: "Box with its own width", package: nil),
        Environment(name: "frame", body: "\\frametitle{${1:Title}}\n$2", argument: "", detail: "Beamer slide", package: nil),
        Environment(
            name: "columns", body: "\\column{0.5\\textwidth}\n$1\n\\column{0.5\\textwidth}\n", argument: "", detail: "Beamer columns",
            package: nil),
        Environment(name: "theorem", body: "$1", argument: "", detail: "Theorem", package: "amsthm"),
        Environment(name: "lemma", body: "$1", argument: "", detail: "Lemma", package: "amsthm"),
        Environment(name: "proof", body: "$1", argument: "", detail: "Proof", package: "amsthm"),
        Environment(name: "definition", body: "$1", argument: "", detail: "Definition", package: "amsthm"),
        Environment(name: "tikzpicture", body: "\\draw (0,0) -- (${1:1},${2:1});", argument: "", detail: "TikZ drawing", package: "tikz"),
        Environment(
            name: "thebibliography", body: "\\bibitem{${1:key}} ${2:Reference}", argument: "{9}", detail: "Manual bibliography",
            package: nil),
    ]

    public static let commandsByName: [String: Command] = Dictionary(commands.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
    public static let environmentsByName: [String: Environment] = Dictionary(
        environments.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })

    /// Packages known to provide a command, for the "add \usepackage" quick fix.
    public static func package(forCommand name: String) -> String? {
        if let package = commandsByName[name]?.package { return package }
        let extra: [String: String] = [
            "mathbb": "amssymb", "mathfrak": "amssymb", "checkmark": "amssymb", "therefore": "amssymb", "intertext": "amsmath",
            "tag": "amsmath", "numberwithin": "amsmath", "DeclareMathOperator": "amsmath", "hypersetup": "hyperref",
            "definecolor": "xcolor", "color": "xcolor", "colorbox": "xcolor", "geometry": "geometry", "subcaption": "subcaption",
            "captionof": "caption", "lipsum": "lipsum", "blindtext": "blindtext", "num": "siunitx", "unit": "siunitx",
            "tikz": "tikz", "usetikzlibrary": "tikz", "lstset": "listings", "multirow": "multirow", "ding": "pifont",
            "euro": "eurosym", "cancel": "cancel", "bm": "bm", "boldsymbol": "amsmath", "Bbbk": "amssymb", "llbracket": "stmaryrd",
            "mathscr": "mathrsfs", "SIrange": "siunitx", "newtheorem": "amsthm", "qedhere": "amsthm", "xrightarrow": "amsmath",
            "doublespacing": "setspace", "onehalfspacing": "setspace", "fancyhead": "fancyhdr", "pagestyle": "fancyhdr",
            "todo": "todonotes", "nomenclature": "nomencl", "glossary": "glossaries", "dfrac": "amsmath", "tfrac": "amsmath",
        ]
        return extra[name]
    }

    public static func package(forEnvironment name: String) -> String? {
        if let package = environmentsByName[name]?.package { return package }
        let extra: [String: String] = [
            "align": "amsmath", "aligned": "amsmath", "split": "amsmath", "multline": "amsmath", "matrix": "amsmath",
            "vmatrix": "amsmath", "subfigure": "subcaption", "longtable": "longtable", "tabularx": "tabularx", "minted": "minted",
            "multicols": "multicol", "wrapfigure": "wrapfig", "algorithm": "algorithm", "algorithmic": "algpseudocode",
            "landscape": "pdflscape", "tcolorbox": "tcolorbox", "forest": "forest", "axis": "pgfplots",
        ]
        return extra[name]
    }

    /// Fills a snippet: `${1:text}` → text, `$1`/`$0` → nothing. Returns the text and where the
    /// caret goes: the lowest-numbered placeholder selected, else `$0`, else the end.
    public static func expand(_ snippet: String) -> (text: String, selection: NSRange, stops: [NSRange]) {
        let units = Array(snippet.utf16)
        var out: [UInt16] = []
        var stops: [(number: Int, range: NSRange)] = []
        var i = 0
        while i < units.count {
            if units[i] == 36, i + 1 < units.count {  // $
                if units[i + 1] == 123, let close = units[(i + 2)...].firstIndex(of: 125),
                    let colon = units[(i + 2)..<close].firstIndex(of: 58),
                    let number = Int(String(utf16CodeUnits: Array(units[(i + 2)..<colon]), count: colon - i - 2))
                {
                    let text = units[(colon + 1)..<close]
                    stops.append((number, NSRange(location: out.count, length: text.count)))
                    out += text
                    i = close + 1
                    continue
                }
                if units[i + 1] >= 48, units[i + 1] <= 57 {
                    stops.append((Int(units[i + 1]) - 48, NSRange(location: out.count, length: 0)))
                    i += 2
                    continue
                }
            }
            out.append(units[i])
            i += 1
        }
        let text = String(utf16CodeUnits: out, count: out.count)
        let first = stops.filter { $0.number > 0 }.min { $0.number < $1.number }?.range
        let final = stops.first { $0.number == 0 }?.range
        // Tab walks the placeholders in order, ending at `$0`.
        let ordered = stops.filter { $0.number > 0 }.sorted { $0.number < $1.number }.map(\.range) + (final.map { [$0] } ?? [])
        return (text, first ?? final ?? NSRange(location: out.count, length: 0), ordered)
    }
}
