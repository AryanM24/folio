public import AppKit
import CoreText

/// A small native math typesetter: LaTeX math in, a crisp image out, in about a millisecond.
///
/// It's the instant preview (hover, the equation editor, the palette) that shows before the
/// real compile finishes. It covers what people type most: scripts, fractions, roots, big
/// operators with limits, accents, `\left…\right`, matrices, cases and aligned rows, Greek,
/// relations and arrows, `\mathbb`/`\mathcal`/`\mathbf`, `\text`. Anything it doesn't know is
/// drawn as its name, so the preview never fails silently. The compiled PDF is the truth.
public nonisolated enum MathRender {
    public struct Options: Sendable {
        public var fontSize: CGFloat = 18
        public var color: NSColor = .labelColor
        /// Display style: big operators get limits above and below, fractions stay full size.
        public var display = true
        public var padding: CGFloat = 4
        public init() {}
    }

    /// Size and drawing of the formula, for callers that draw it themselves.
    public struct Rendered {
        public var size: CGSize
        public var baseline: CGFloat
        let box: Box
        let options: Options

        public func draw(in context: CGContext, at origin: CGPoint) {
            box.draw(context, CGPoint(x: origin.x + options.padding, y: origin.y + options.padding + box.descent), options.color.cgColor)
        }
    }

    public static func layout(_ latex: String, options: Options = Options()) -> Rendered {
        var parser = Parser(Array(latex.utf16))
        let nodes = parser.parseList(until: nil)
        let style = Style(size: options.fontSize, display: options.display)
        let box = Typesetter.list(nodes, style)
        let size = CGSize(width: ceil(box.width + options.padding * 2), height: ceil(box.ascent + box.descent + options.padding * 2))
        return Rendered(size: size, baseline: box.descent + options.padding, box: box, options: options)
    }

    /// An image that redraws in the current appearance, so dynamic colors stay right in dark mode.
    public static func image(_ latex: String, options: Options = Options()) -> NSImage {
        let rendered = layout(latex, options: options)
        let image = NSImage(size: rendered.size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            var options = rendered.options
            options.color = options.color.usingColorSpace(.sRGB) ?? options.color
            Rendered(size: rendered.size, baseline: rendered.baseline, box: rendered.box, options: options).draw(in: context, at: .zero)
            _ = rect
            return true
        }
        image.accessibilityDescription = MathSpeech.describe(latex)
        return image
    }

    // MARK: Nodes

    indirect enum Node {
        case glyph(String, Kind)
        case group([Node])
        case scripts(base: Node, sup: Node?, sub: Node?)
        /// `full`: \\dfrac keeps full-size parts even inline.
        case fraction(Node, Node, bar: Bool, full: Bool = false)
        case root(Node, index: Node?)
        case accent(Node, String, stretch: Bool)
        case bigOperator(String, limits: Bool)
        case delimited(String, Node, String)
        case text(String)
        case space(CGFloat)
        case table([[Node]], left: String, right: String, alignment: TableAlignment)
        case unknown(String)
    }

    enum Kind { case ordinary, binary, relation, punctuation, open, close, function, largeOp }
    enum TableAlignment { case centered, alternatingRightLeft, leftLeft }

    // MARK: Symbols

    static let symbols: [String: (String, Kind)] = {
        var t: [String: (String, Kind)] = [:]
        let greek: [(String, String)] = [
            ("alpha", "α"), ("beta", "β"), ("gamma", "γ"), ("delta", "δ"), ("epsilon", "ϵ"), ("varepsilon", "ε"), ("zeta", "ζ"),
            ("eta", "η"), ("theta", "θ"), ("vartheta", "ϑ"), ("iota", "ι"), ("kappa", "κ"), ("lambda", "λ"), ("mu", "μ"), ("nu", "ν"),
            ("xi", "ξ"), ("pi", "π"), ("varpi", "ϖ"), ("rho", "ρ"), ("varrho", "ϱ"), ("sigma", "σ"), ("varsigma", "ς"), ("tau", "τ"),
            ("upsilon", "υ"), ("phi", "ϕ"), ("varphi", "φ"), ("chi", "χ"), ("psi", "ψ"), ("omega", "ω"), ("Gamma", "Γ"), ("Delta", "Δ"),
            ("Theta", "Θ"), ("Lambda", "Λ"), ("Xi", "Ξ"), ("Pi", "Π"), ("Sigma", "Σ"), ("Upsilon", "Υ"), ("Phi", "Φ"), ("Psi", "Ψ"),
            ("Omega", "Ω"),
        ]
        for (name, ch) in greek { t[name] = (ch, .ordinary) }
        let binary: [(String, String)] = [
            ("pm", "±"), ("mp", "∓"), ("times", "×"), ("div", "÷"), ("cdot", "⋅"), ("ast", "∗"), ("star", "⋆"), ("circ", "∘"),
            ("bullet", "∙"), ("cup", "∪"), ("cap", "∩"), ("setminus", "∖"), ("wedge", "∧"), ("land", "∧"), ("vee", "∨"), ("lor", "∨"),
            ("oplus", "⊕"), ("otimes", "⊗"), ("odot", "⊙"),
        ]
        for (name, ch) in binary { t[name] = (ch, .binary) }
        let relations: [(String, String)] = [
            ("leq", "≤"), ("le", "≤"), ("geq", "≥"), ("ge", "≥"), ("neq", "≠"), ("ne", "≠"), ("approx", "≈"), ("equiv", "≡"),
            ("sim", "∼"), ("simeq", "≃"), ("cong", "≅"), ("propto", "∝"), ("ll", "≪"), ("gg", "≫"), ("in", "∈"), ("notin", "∉"),
            ("ni", "∋"), ("subset", "⊂"), ("supset", "⊃"), ("subseteq", "⊆"), ("supseteq", "⊇"), ("to", "→"), ("rightarrow", "→"),
            ("leftarrow", "←"), ("gets", "←"), ("Rightarrow", "⇒"), ("Leftarrow", "⇐"), ("leftrightarrow", "↔"), ("Leftrightarrow", "⇔"),
            ("iff", "⟺"), ("implies", "⟹"), ("mapsto", "↦"), ("longrightarrow", "⟶"), ("uparrow", "↑"), ("downarrow", "↓"),
            ("perp", "⊥"), ("parallel", "∥"), ("mid", "∣"), ("models", "⊨"), ("vdash", "⊢"), ("coloneqq", "≔"), ("prec", "≺"),
            ("succ", "≻"),
        ]
        for (name, ch) in relations { t[name] = (ch, .relation) }
        let ordinary: [(String, String)] = [
            ("infty", "∞"), ("partial", "∂"), ("nabla", "∇"), ("forall", "∀"), ("exists", "∃"), ("nexists", "∄"), ("emptyset", "∅"),
            ("varnothing", "∅"), ("neg", "¬"), ("lnot", "¬"), ("angle", "∠"), ("triangle", "△"), ("hbar", "ℏ"), ("ell", "ℓ"),
            ("Re", "ℜ"), ("Im", "ℑ"), ("aleph", "ℵ"), ("prime", "′"), ("ldots", "…"), ("dots", "…"), ("cdots", "⋯"), ("vdots", "⋮"),
            ("ddots", "⋱"), ("degree", "°"), ("checkmark", "✓"), ("dagger", "†"), ("top", "⊤"), ("bot", "⊥"), ("therefore", "∴"),
            ("because", "∵"), ("langle", "⟨"), ("rangle", "⟩"), ("lfloor", "⌊"), ("rfloor", "⌋"), ("lceil", "⌈"), ("rceil", "⌉"),
            ("vert", "|"), ("Vert", "‖"), ("lvert", "|"), ("rvert", "|"), ("lVert", "‖"), ("rVert", "‖"), ("{", "{"), ("}", "}"),
            ("%", "%"), ("$", "$"), ("&", "&"), ("#", "#"), ("_", "_"),
        ]
        for (name, ch) in ordinary { t[name] = (ch, .ordinary) }
        for name in ["langle", "lfloor", "lceil", "{"] { t[name]?.1 = .open }
        for name in ["rangle", "rfloor", "rceil", "}"] { t[name]?.1 = .close }
        return t
    }()

    static let bigOperators: [String: String] = [
        "sum": "∑", "prod": "∏", "coprod": "∐", "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮", "bigcup": "⋃", "bigcap": "⋂",
        "bigoplus": "⨁", "bigotimes": "⨂", "bigvee": "⋁", "bigwedge": "⋀",
    ]
    static let functions: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "log", "ln", "lg", "exp",
        "lim", "liminf", "limsup", "max", "min", "sup", "inf", "det", "dim", "ker", "deg", "gcd", "arg", "Pr", "hom", "mod",
    ]
    static let accents: [String: (String, Bool)] = [
        "hat": ("^", false), "widehat": ("^", true), "bar": ("¯", false), "overline": ("¯", true), "vec": ("→", false),
        "overrightarrow": ("→", true), "dot": ("˙", false), "ddot": ("¨", false), "tilde": ("~", false), "widetilde": ("~", true),
        "check": ("ˇ", false), "breve": ("˘", false), "acute": ("´", false), "grave": ("`", false), "underline": ("_", true),
    ]

    // MARK: Parser

    struct Parser {
        let s: [UInt16]
        var i = 0
        var depth = 0
        init(_ s: [UInt16]) { self.s = s }

        var atEnd: Bool { i >= s.count }
        func peek(_ offset: Int = 0) -> UInt16? { i + offset < s.count ? s[i + offset] : nil }

        mutating func skipSpaces() { while let c = peek(), c == 32 || c == 10 || c == 9 { i += 1 } }

        mutating func name() -> String {
            let start = i
            while let c = peek(), (c >= 65 && c <= 90) || (c >= 97 && c <= 122) { i += 1 }
            if i == start, !atEnd { i += 1 }  // a control symbol: \, \{ \|
            return String(utf16CodeUnits: Array(s[start..<i]), count: i - start)
        }

        /// Reads raw text inside `{…}` (for \text, \mathrm, \begin).
        mutating func rawGroup() -> String {
            skipSpaces()
            guard peek() == 123 else {
                if atEnd { return "" }
                let c = s[i]
                i += 1
                return String(utf16CodeUnits: [c], count: 1)
            }
            i += 1
            var level = 1
            let start = i
            while let c = peek() {
                if c == 92 {
                    i += 2
                    continue
                }
                if c == 123 { level += 1 }
                if c == 125 {
                    level -= 1
                    if level == 0 { break }
                }
                i += 1
            }
            let end = min(i, s.count)
            i = min(s.count, i + 1)
            return String(utf16CodeUnits: Array(s[start..<end]), count: end - start)
        }

        /// One argument: a group or a single token.
        mutating func argument() -> Node {
            skipSpaces()
            guard let c = peek() else { return .group([]) }
            if c == 123 {
                i += 1
                return .group(parseList(until: 125))
            }
            return atom() ?? .group([])
        }

        mutating func optionalArgument() -> Node? {
            skipSpaces()
            guard peek() == 91 else { return nil }
            i += 1
            return .group(parseList(until: 93))
        }

        mutating func parseList(until close: UInt16?) -> [Node] {
            depth += 1
            defer { depth -= 1 }
            guard depth < 40 else {
                i = s.count
                return [.unknown("…")]
            }
            var out: [Node] = []
            while let c = peek() {
                if let close, c == close {
                    i += 1
                    return out
                }
                if c == 125 {  // a stray }
                    i += 1
                    continue
                }
                if c == 94 || c == 95 {  // ^ _
                    i += 1
                    let arg = argument()
                    let base = out.popLast() ?? .group([])
                    if case .scripts(let b, let sup, let sub) = base {
                        out.append(c == 94 ? .scripts(base: b, sup: arg, sub: sub) : .scripts(base: b, sup: sup, sub: arg))
                    } else {
                        out.append(c == 94 ? .scripts(base: base, sup: arg, sub: nil) : .scripts(base: base, sup: nil, sub: arg))
                    }
                    continue
                }
                if c == 39 {  // ' prime
                    i += 1
                    let base = out.popLast() ?? .group([])
                    out.append(.scripts(base: base, sup: .glyph("′", .ordinary), sub: nil))
                    continue
                }
                if c == 92, peek(1) == 92 || peek(1) == 38 { break }  // \\ ends a row; let the caller see it
                if c == 38 { break }  // & ends a cell
                if c == 92, isCommand("right") || isCommand("end") { break }
                if let node = atom() { out.append(node) }
            }
            return out
        }

        func isCommand(_ word: String) -> Bool {
            let w = Array(word.utf16)
            guard i + w.count < s.count + 0, i + 1 + w.count <= s.count else { return false }
            return Array(s[(i + 1)..<(i + 1 + w.count)]) == w
                && (i + 1 + w.count == s.count
                    || !((s[i + 1 + w.count] >= 65 && s[i + 1 + w.count] <= 90) || (s[i + 1 + w.count] >= 97 && s[i + 1 + w.count] <= 122)))
        }

        mutating func atom() -> Node? {
            guard let c = peek() else { return nil }
            switch c {
            case 32, 10, 9:
                i += 1
                return nil
            case 123:
                i += 1
                return .group(parseList(until: 125))
            case 92:
                i += 1
                return command(name())
            default:
                i += 1
                let ch = String(utf16CodeUnits: [c], count: 1)
                switch ch {
                case "+", "-", "*": return .glyph(ch == "-" ? "−" : ch == "*" ? "∗" : ch, .binary)
                case "=", "<", ">", ":": return .glyph(ch, .relation)
                case ",", ";": return .glyph(ch, .punctuation)
                case "(", "[": return .glyph(ch, .open)
                case ")", "]": return .glyph(ch, .close)
                case "~": return .space(0.28)
                default: return .glyph(ch, .ordinary)
                }
            }
        }

        mutating func command(_ name: String) -> Node {
            switch name {
            case "frac", "dfrac", "tfrac", "cfrac":
                let a = argument()
                return .fraction(a, argument(), bar: true, full: name == "dfrac" || name == "cfrac")
            case "binom":
                let a = argument()
                return .delimited("(", .fraction(a, argument(), bar: false), ")")
            case "sqrt":
                let index = optionalArgument()
                return .root(argument(), index: index)
            case "text", "textrm", "mathrm", "operatorname", "textnormal", "mbox", "textit", "textbf":
                return .text(rawGroup())
            case "mathbb", "mathcal", "mathbf", "boldsymbol", "bm", "mathfrak", "mathscr", "mathsf", "mathtt", "mathit":
                return .group(Self.styled(rawGroup(), name))
            case "left":
                let open = delimiter()
                let body = parseList(until: nil)
                var close = "."
                if isCommand("right") {
                    i += 6
                    close = delimiter()
                }
                return .delimited(open, .group(body), close)
            case "right":
                i += 0
                return .group([])
            case "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr", "biggl", "biggr":
                let d = delimiter()
                return .glyph(d == "." ? "" : d, .ordinary)
            case "begin":
                return environment(rawGroup())
            case "quad": return .space(1)
            case "qquad": return .space(2)
            case ",", "thinspace": return .space(0.17)
            case ":", ">", "medspace": return .space(0.22)
            case ";", "thickspace": return .space(0.28)
            case "!": return .space(-0.17)
            case " ": return .space(0.28)
            case "displaystyle", "textstyle", "limits", "nolimits", "nonumber", "notag", "label", "tag":
                if name == "label" || name == "tag" { _ = rawGroup() }
                return .group([])
            case "not":
                let next = argument()
                return .group([next, .space(-0.6), .glyph("/", .ordinary)])
            default:
                if let (ch, kind) = MathRender.symbols[name] { return .glyph(ch, kind) }
                if let op = MathRender.bigOperators[name] { return .bigOperator(op, limits: !name.contains("int")) }
                if MathRender.functions.contains(name) { return .glyph(name, .function) }
                if let (mark, stretch) = MathRender.accents[name] { return .accent(argument(), mark, stretch: stretch) }
                return .unknown("\\" + name)
            }
        }

        mutating func delimiter() -> String {
            skipSpaces()
            guard let c = peek() else { return "." }
            i += 1
            if c == 92 {
                let n = name()
                if let (ch, _) = MathRender.symbols[n] { return ch }
                return n == "|" ? "‖" : "."
            }
            return String(utf16CodeUnits: [c], count: 1)
        }

        mutating func environment(_ name: String) -> Node {
            var rows: [[Node]] = []
            var row: [Node] = []
            while !atEnd {
                let cell = parseList(until: nil)
                row.append(.group(cell))
                if peek() == 38 {
                    i += 1
                    continue
                }
                if peek() == 92, peek(1) == 92 {
                    i += 2
                    rows.append(row)
                    row = []
                    continue
                }
                if peek() == 92, isCommand("end") {
                    i += 4
                    _ = rawGroup()
                    break
                }
                if peek() == 92, isCommand("right") { break }
                if !atEnd { i += 1 }
            }
            if !row.isEmpty, !(row.count == 1 && isEmpty(row[0])) { rows.append(row) }
            let delims: (String, String) =
                switch name {
                case "pmatrix": ("(", ")")
                case "bmatrix": ("[", "]")
                case "Bmatrix": ("{", "}")
                case "vmatrix": ("|", "|")
                case "Vmatrix": ("‖", "‖")
                case "cases": ("{", ".")
                default: (".", ".")
                }
            let alignment: TableAlignment =
                name.hasPrefix("align") || name == "aligned" || name == "split" || name == "eqnarray"
                ? .alternatingRightLeft
                : name == "cases" ? .leftLeft : .centered
            return .table(rows, left: delims.0, right: delims.1, alignment: alignment)
        }

        func isEmpty(_ node: Node) -> Bool {
            if case .group(let items) = node { return items.isEmpty }
            return false
        }

        static func styled(_ text: String, _ style: String) -> [Node] {
            text.unicodeScalars.compactMap { scalar -> Node? in
                guard scalar != " " else { return nil }
                let mapped = MathAlphabet.map(scalar, style: style)
                return .glyph(String(mapped), .ordinary)
            }
        }
    }

    // MARK: Layout

    struct Style {
        var size: CGFloat
        var display: Bool
        var scriptLevel = 0
        var script: Style {
            var s = self
            s.size = scriptLevel == 0 ? size * 0.7 : size * 0.8
            s.display = false
            s.scriptLevel += 1
            return s
        }
        var em: CGFloat { size }
        var axis: CGFloat { size * 0.25 }
    }

    /// A laid-out piece: width and how far it reaches above and below the baseline.
    struct Box {
        var width: CGFloat
        var ascent: CGFloat
        var descent: CGFloat
        /// Draws with the baseline-left corner at `origin` (y up).
        var draw: (CGContext, CGPoint, CGColor) -> Void

        static var empty: Box { Box(width: 0, ascent: 0, descent: 0) { _, _, _ in } }
    }

    enum Typesetter {
        static let fontName = "STIXTwoMath-Regular"

        static func font(_ size: CGFloat) -> CTFont {
            let font = CTFontCreateWithName(fontName as CFString, size, nil)
            return font
        }

        static func glyphs(_ text: String, _ style: Style, italic: Bool = false, size: CGFloat? = nil) -> Box {
            let size = size ?? style.size
            var display = text
            if italic { display = String(String.UnicodeScalarView(text.unicodeScalars.map { MathAlphabet.italic($0) })) }
            let attributed = NSAttributedString(string: display, attributes: [.font: font(size) as Any, .foregroundColor: NSColor.black])
            let line = CTLineCreateWithAttributedString(attributed)
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let tight = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let xHeight = CTFontGetXHeight(font(size))
            let ascent = max(tight.isNull ? xHeight : tight.maxY, xHeight * 0.9)
            let descent = max(tight.isNull ? 0 : -tight.minY, 0)
            return Box(width: width, ascent: ascent, descent: descent) { context, origin, color in
                let colored = NSAttributedString(
                    string: display, attributes: [.font: font(size) as Any, .foregroundColor: NSColor(cgColor: color) ?? .black])
                let line = CTLineCreateWithAttributedString(colored)
                context.textPosition = origin
                CTLineDraw(line, context)
            }
        }

        /// The glyphs' ink, relative to the baseline origin.
        static func inkBounds(_ text: String, size: CGFloat) -> CGRect {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font(size) as Any]))
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            return bounds.isNull ? CGRect(x: 0, y: size * 0.5, width: size * 0.3, height: size * 0.1) : bounds
        }

        static func spacing(_ left: Kind?, _ right: Kind, _ style: Style) -> CGFloat {
            guard let left, style.scriptLevel == 0 else { return 0 }
            let em = style.em
            switch (left, right) {
            case (_, .binary) where left != .open && left != .binary && left != .relation && left != .punctuation: return em * 4 / 18
            case (.binary, _) where right != .close: return em * 4 / 18
            case (_, .relation) where left != .relation && left != .open: return em * 5 / 18
            case (.relation, _) where right != .relation && right != .close && right != .punctuation: return em * 5 / 18
            case (.punctuation, _): return em * 3 / 18
            case (.function, .ordinary), (.function, .open), (.largeOp, .ordinary), (.largeOp, .function): return em * 3 / 18
            case (.ordinary, .function), (.close, .function): return em * 3 / 18
            default: return 0
            }
        }

        static func kind(of node: Node) -> Kind {
            switch node {
            case .glyph(_, let k): return k
            case .bigOperator: return .largeOp
            case .scripts(let base, _, _): return kind(of: base)
            case .delimited: return .ordinary
            default: return .ordinary
            }
        }

        static func list(_ nodes: [Node], _ style: Style) -> Box {
            var boxes: [(CGFloat, Box)] = []
            var x: CGFloat = 0
            var previous: Kind?
            for (index, node) in nodes.enumerated() {
                var k = kind(of: node)
                // A binary operator at the start or after an operator is a unary sign.
                if k == .binary,
                    previous == nil || previous == .binary || previous == .relation || previous == .open || previous == .punctuation
                {
                    k = .ordinary
                }
                if k == .binary, index == nodes.count - 1 { k = .ordinary }
                x += spacing(previous, k, style)
                let box = single(node, style)
                boxes.append((x, box))
                x += box.width
                if case .space = node {} else { previous = k }
            }
            let ascent = boxes.map(\.1.ascent).max() ?? 0
            let descent = boxes.map(\.1.descent).max() ?? 0
            return Box(width: x, ascent: ascent, descent: descent) { context, origin, color in
                for (offset, box) in boxes { box.draw(context, CGPoint(x: origin.x + offset, y: origin.y), color) }
            }
        }

        static func single(_ node: Node, _ style: Style) -> Box {
            switch node {
            case .glyph(let text, let kind):
                let isLetter = text.unicodeScalars.count == 1 && text.unicodeScalars.first.map { CharacterSet.letters.contains($0) } == true
                let italic =
                    kind == .ordinary && isLetter
                    && !(text.unicodeScalars.first!.value >= 0x391 && text.unicodeScalars.first!.value <= 0x3A9)
                return glyphs(text, style, italic: italic && text.unicodeScalars.first!.value < 0x1D400)
            case .group(let nodes):
                return list(nodes, style)
            case .text(let text):
                return glyphs(text, style)
            case .space(let em):
                return Box(width: em * style.em, ascent: 0, descent: 0) { _, _, _ in }
            case .unknown(let name):
                return glyphs(name, style)
            case .scripts(let base, let sup, let sub):
                if case .bigOperator(let op, let limits) = base, limits, style.display {
                    return limitsBox(single(.bigOperator(op, limits: true), style), sup: sup, sub: sub, style)
                }
                if case .glyph(let name, .function) = base, style.display,
                    ["lim", "liminf", "limsup", "max", "min", "sup", "inf", "det", "Pr"].contains(name)
                {
                    return limitsBox(single(base, style), sup: sup, sub: sub, style)
                }
                let b = single(base, style)
                let script = style.script
                let supBox = sup.map { single($0, script) }
                let subBox = sub.map { single($0, script) }
                var supShift = max(b.ascent - script.size * 0.25, style.size * 0.38)
                var subShift = max(b.descent + script.size * 0.1, style.size * 0.18)
                if let supBox, let subBox {
                    // Keep a gap between the two scripts.
                    let gap = (supShift - supBox.descent) - (subBox.ascent - subShift)
                    if gap < style.size * 0.12 {
                        let extra = (style.size * 0.12 - gap) / 2
                        supShift += extra
                        subShift += extra
                    }
                }
                let italicCorrection: CGFloat = style.size * 0.03
                let width = b.width + italicCorrection + max(supBox?.width ?? 0, subBox?.width ?? 0) + style.size * 0.04
                let ascent = max(b.ascent, (supBox.map { supShift + $0.ascent }) ?? 0)
                let descent = max(b.descent, (subBox.map { subShift + $0.descent }) ?? 0)
                return Box(width: width, ascent: ascent, descent: descent) { context, origin, color in
                    b.draw(context, origin, color)
                    supBox?.draw(context, CGPoint(x: origin.x + b.width + italicCorrection, y: origin.y + supShift), color)
                    subBox?.draw(context, CGPoint(x: origin.x + b.width, y: origin.y - subShift), color)
                }
            case .fraction(let numerator, let denominator, let bar, let full):
                let inner = (style.display || full) && style.scriptLevel == 0 ? style : style.script
                let n = single(numerator, inner)
                let d = single(denominator, inner)
                let thickness = max(1, style.size * 0.05)
                let gap = style.size * 0.12
                let pad = style.size * 0.1
                let width = max(n.width, d.width) + pad * 2
                let axis = style.axis
                let ascent = axis + thickness / 2 + gap + n.descent + n.ascent
                let descent = -(axis - thickness / 2 - gap - d.ascent) + d.descent
                return Box(width: width, ascent: ascent, descent: max(descent, 0)) { context, origin, color in
                    n.draw(
                        context, CGPoint(x: origin.x + (width - n.width) / 2, y: origin.y + axis + thickness / 2 + gap + n.descent), color)
                    d.draw(
                        context, CGPoint(x: origin.x + (width - d.width) / 2, y: origin.y + axis - thickness / 2 - gap - d.ascent), color)
                    if bar {
                        context.setFillColor(color)
                        context.fill(
                            CGRect(x: origin.x + pad / 2, y: origin.y + axis - thickness / 2, width: width - pad, height: thickness))
                    }
                }
            case .root(let body, let index):
                let b = single(body, style)
                let thickness = max(1, style.size * 0.05)
                let gap = style.size * 0.1
                let hook = style.size * 0.55
                let indexBox = index.map { single($0, style.script.script) }
                let lead = max(0, (indexBox?.width ?? 0) - hook * 0.5)
                let top = b.ascent + gap + thickness
                let bottom = b.descent
                let width = lead + hook + b.width + style.size * 0.08
                return Box(width: width, ascent: top + thickness, descent: bottom) { context, origin, color in
                    let x0 = origin.x + lead
                    context.setStrokeColor(color)
                    context.setLineWidth(thickness)
                    context.setLineJoin(.round)
                    context.setLineCap(.round)
                    context.beginPath()
                    context.move(to: CGPoint(x: x0, y: origin.y + (top - bottom) * 0.42))
                    context.addLine(to: CGPoint(x: x0 + hook * 0.25, y: origin.y + (top - bottom) * 0.5))
                    context.addLine(to: CGPoint(x: x0 + hook * 0.55, y: origin.y - bottom))
                    context.addLine(to: CGPoint(x: x0 + hook, y: origin.y + top))
                    context.addLine(to: CGPoint(x: x0 + hook + b.width + style.size * 0.05, y: origin.y + top))
                    context.strokePath()
                    b.draw(context, CGPoint(x: x0 + hook, y: origin.y), color)
                    indexBox?.draw(context, CGPoint(x: origin.x, y: origin.y + top * 0.55), color)
                }
            case .accent(let body, let mark, let stretch):
                let b = single(body, style)
                let isUnder = mark == "_"
                let thickness = max(1, style.size * 0.05)
                if stretch || mark == "¯" || isUnder {
                    let lift = isUnder ? -(b.descent + style.size * 0.12) : b.ascent + style.size * 0.12
                    if mark == "^" || mark == "~" || mark == "→" {
                        let markBox = glyphs(mark == "→" ? "→" : mark == "^" ? "ˆ" : "˜", style)
                        let scale = max(1, b.width / max(markBox.width, 1))
                        return Box(width: b.width, ascent: b.ascent + markBox.ascent * 0.9, descent: b.descent) { context, origin, color in
                            b.draw(context, origin, color)
                            context.saveGState()
                            context.translateBy(x: origin.x, y: origin.y + b.ascent - markBox.ascent * 0.2)
                            context.scaleBy(x: scale, y: 1)
                            markBox.draw(context, .zero, color)
                            context.restoreGState()
                        }
                    }
                    return Box(width: b.width, ascent: max(b.ascent, lift + thickness), descent: max(b.descent, -lift + thickness)) {
                        context, origin, color in
                        b.draw(context, origin, color)
                        context.setFillColor(color)
                        context.fill(
                            CGRect(
                                x: origin.x + style.size * 0.03, y: origin.y + lift, width: b.width - style.size * 0.06, height: thickness))
                    }
                }
                // Sit the mark's ink just above the base's ink, centered on it.
                let glyph = ["^": "ˆ", "~": "˜"][mark] ?? mark
                let markSize = glyph == "→" ? style.size * 0.7 : style.size
                let markBox = glyphs(glyph, style, size: markSize)
                let ink = inkBounds(glyph, size: markSize)
                let markShift = b.ascent + style.size * 0.06 - ink.minY
                let dx = (b.width - ink.width) / 2 - ink.minX + (b.width < style.size * 0.7 ? style.size * 0.04 : 0)
                return Box(width: b.width, ascent: markShift + ink.maxY, descent: b.descent) { context, origin, color in
                    b.draw(context, origin, color)
                    markBox.draw(context, CGPoint(x: origin.x + dx, y: origin.y + markShift), color)
                }
            case .bigOperator(let op, _):
                let size = style.display ? style.size * 1.45 : style.size * 1.1
                let box = glyphs(op, style, size: size)
                // Center on the math axis.
                let shift = style.axis - (box.ascent - box.descent) / 2
                return Box(width: box.width, ascent: box.ascent + shift, descent: max(0, box.descent - shift)) { context, origin, color in
                    box.draw(context, CGPoint(x: origin.x, y: origin.y + shift), color)
                }
            case .delimited(let open, let body, let close):
                let b = single(body, style)
                let height = max(b.ascent + b.descent, style.size * 0.9)
                let left = delimiterBox(open, height: height, center: (b.ascent - b.descent) / 2, style)
                let right = delimiterBox(close, height: height, center: (b.ascent - b.descent) / 2, style)
                let pad = style.size * 0.05
                return Box(
                    width: left.width + b.width + right.width + pad * 2, ascent: max(b.ascent, left.ascent),
                    descent: max(b.descent, left.descent)
                ) {
                    context, origin, color in
                    left.draw(context, origin, color)
                    b.draw(context, CGPoint(x: origin.x + left.width + pad, y: origin.y), color)
                    right.draw(context, CGPoint(x: origin.x + left.width + b.width + pad * 2, y: origin.y), color)
                }
            case .table(let rows, let open, let close, let alignment):
                let cellStyle = style
                let cells = rows.map { $0.map { single($0, cellStyle) } }
                let columns = cells.map(\.count).max() ?? 0
                guard columns > 0 else { return .empty }
                var widths = [CGFloat](repeating: 0, count: columns)
                for row in cells { for (c, box) in row.enumerated() { widths[c] = max(widths[c], box.width) } }
                let rowGap = style.size * 0.35
                let columnGap = alignment == .alternatingRightLeft ? 0 : style.size * 0.8
                let heights = cells.map { row in (row.map(\.ascent).max() ?? 0, row.map(\.descent).max() ?? 0) }
                let total = heights.reduce(0) { $0 + $1.0 + $1.1 } + rowGap * CGFloat(max(0, cells.count - 1))
                let tableWidth = widths.reduce(0, +) + columnGap * CGFloat(max(0, columns - 1))
                // Vertically centered on the math axis.
                let top = style.axis + total / 2
                let inner = Box(width: tableWidth, ascent: top, descent: max(0, total - top)) { context, origin, color in
                    var y = origin.y + top
                    for (r, row) in cells.enumerated() {
                        y -= heights[r].0
                        var x = origin.x
                        for (c, box) in row.enumerated() {
                            let slack = widths[c] - box.width
                            let dx: CGFloat =
                                switch alignment {
                                case .centered: slack / 2
                                case .leftLeft: 0
                                case .alternatingRightLeft: c % 2 == 0 ? slack : 0
                                }
                            box.draw(context, CGPoint(x: x + dx, y: y), color)
                            x += widths[c] + (alignment == .alternatingRightLeft && c % 2 == 0 ? 0 : columnGap)
                        }
                        y -= heights[r].1 + rowGap
                    }
                }
                if open == "." && close == "." { return inner }
                let body = Box(width: inner.width + style.size * 0.2, ascent: inner.ascent, descent: inner.descent) {
                    context, origin, color in
                    inner.draw(context, CGPoint(x: origin.x + style.size * 0.1, y: origin.y), color)
                }
                let height = body.ascent + body.descent
                let center = (body.ascent - body.descent) / 2
                let left = delimiterBox(open, height: height, center: center, style)
                let right = delimiterBox(close, height: height, center: center, style)
                return Box(
                    width: left.width + body.width + right.width, ascent: max(body.ascent, left.ascent),
                    descent: max(body.descent, left.descent)
                ) {
                    context, origin, color in
                    left.draw(context, origin, color)
                    body.draw(context, CGPoint(x: origin.x + left.width, y: origin.y), color)
                    right.draw(context, CGPoint(x: origin.x + left.width + body.width, y: origin.y), color)
                }
            }
        }

        static func limitsBox(_ opBox: Box, sup: Node?, sub: Node?, _ style: Style) -> Box {
            let script = style.script
            let supBox = sup.map { single($0, script) }
            let subBox = sub.map { single($0, script) }
            let gap = style.size * 0.1
            let width = max(opBox.width, supBox?.width ?? 0, subBox?.width ?? 0)
            let ascent = opBox.ascent + (supBox.map { gap + $0.descent + $0.ascent } ?? 0)
            let descent = opBox.descent + (subBox.map { gap + $0.ascent + $0.descent } ?? 0)
            return Box(width: width, ascent: ascent, descent: descent) { context, origin, color in
                opBox.draw(context, CGPoint(x: origin.x + (width - opBox.width) / 2, y: origin.y), color)
                if let supBox {
                    supBox.draw(
                        context, CGPoint(x: origin.x + (width - supBox.width) / 2, y: origin.y + opBox.ascent + gap + supBox.descent), color
                    )
                }
                if let subBox {
                    subBox.draw(
                        context, CGPoint(x: origin.x + (width - subBox.width) / 2, y: origin.y - opBox.descent - gap - subBox.ascent), color
                    )
                }
            }
        }

        /// A delimiter stretched vertically to `height`, centered at `center` above the baseline.
        static func delimiterBox(_ d: String, height: CGFloat, center: CGFloat, _ style: Style) -> Box {
            guard d != "." else { return .empty }
            let glyph = glyphs(d, style)
            let natural = max(glyph.ascent + glyph.descent, 1)
            let scale = max(1, height * 1.05 / natural)
            let widthScale = min(1.5, 1 + (scale - 1) * 0.15)
            let width = glyph.width * widthScale
            let ascent = center + height * 1.05 / 2
            let descent = max(0, height * 1.05 / 2 - center)
            return Box(width: width, ascent: ascent, descent: descent) { context, origin, color in
                context.saveGState()
                // Map the glyph's ink box onto [center - h/2, center + h/2].
                let glyphMid = (glyph.ascent - glyph.descent) / 2
                context.translateBy(x: origin.x, y: origin.y + center)
                context.scaleBy(x: widthScale, y: scale)
                context.translateBy(x: 0, y: -glyphMid)
                glyph.draw(context, .zero, color)
                context.restoreGState()
            }
        }
    }
}

/// Unicode math alphabets: 𝑥 (italic), ℝ (double-struck), 𝓛 (script), 𝐱 (bold).
nonisolated enum MathAlphabet {
    static func italic(_ s: Unicode.Scalar) -> Unicode.Scalar {
        let v = s.value
        if v == 0x68 { return "\u{210E}" }  // ℎ
        if v >= 0x61, v <= 0x7A { return Unicode.Scalar(0x1D44E + v - 0x61) ?? s }
        if v >= 0x41, v <= 0x5A { return Unicode.Scalar(0x1D434 + v - 0x41) ?? s }
        if v >= 0x3B1, v <= 0x3C9 { return Unicode.Scalar(0x1D6FC + v - 0x3B1) ?? s }
        return s
    }

    static func map(_ s: Unicode.Scalar, style: String) -> Unicode.Scalar {
        let v = s.value
        let upper = v >= 0x41 && v <= 0x5A
        let lower = v >= 0x61 && v <= 0x7A
        let digit = v >= 0x30 && v <= 0x39
        switch style {
        case "mathbb":
            let exceptions: [UInt32: UInt32] = [
                0x43: 0x2102, 0x48: 0x210D, 0x4E: 0x2115, 0x50: 0x2119, 0x51: 0x211A, 0x52: 0x211D, 0x5A: 0x2124,
            ]
            if let e = exceptions[v] { return Unicode.Scalar(e) ?? s }
            if upper { return Unicode.Scalar(0x1D538 + v - 0x41) ?? s }
            if lower { return Unicode.Scalar(0x1D552 + v - 0x61) ?? s }
            if digit { return Unicode.Scalar(0x1D7D8 + v - 0x30) ?? s }
        case "mathcal", "mathscr":
            let exceptions: [UInt32: UInt32] = [
                0x42: 0x212C, 0x45: 0x2130, 0x46: 0x2131, 0x48: 0x210B, 0x49: 0x2110, 0x4C: 0x2112, 0x4D: 0x2133, 0x52: 0x211B,
            ]
            if let e = exceptions[v] { return Unicode.Scalar(e) ?? s }
            if upper { return Unicode.Scalar(0x1D49C + v - 0x41) ?? s }
            if lower { return Unicode.Scalar(0x1D4B6 + v - 0x61) ?? s }
        case "mathfrak":
            let exceptions: [UInt32: UInt32] = [0x43: 0x212D, 0x48: 0x210C, 0x49: 0x2111, 0x52: 0x211C, 0x5A: 0x2128]
            if let e = exceptions[v] { return Unicode.Scalar(e) ?? s }
            if upper { return Unicode.Scalar(0x1D504 + v - 0x41) ?? s }
            if lower { return Unicode.Scalar(0x1D51E + v - 0x61) ?? s }
        case "mathbf", "boldsymbol", "bm":
            if upper { return Unicode.Scalar(0x1D400 + v - 0x41) ?? s }
            if lower { return Unicode.Scalar(0x1D41A + v - 0x61) ?? s }
            if digit { return Unicode.Scalar(0x1D7CE + v - 0x30) ?? s }
        case "mathsf":
            if upper { return Unicode.Scalar(0x1D5A0 + v - 0x41) ?? s }
            if lower { return Unicode.Scalar(0x1D5BA + v - 0x61) ?? s }
        case "mathtt":
            if upper { return Unicode.Scalar(0x1D670 + v - 0x41) ?? s }
            if lower { return Unicode.Scalar(0x1D68A + v - 0x61) ?? s }
        case "mathit":
            return italic(s)
        default: break
        }
        return s
    }
}

/// Reads math aloud for VoiceOver: "x squared plus 1 over 2".
public nonisolated enum MathSpeech {
    public static func describe(_ latex: String) -> String {
        var text = latex
        let replacements: [(String, String)] = [
            ("\\frac", " fraction "), ("\\sqrt", " square root of "), ("^2", " squared "), ("^3", " cubed "), ("^", " to the power "),
            ("_", " sub "), ("\\sum", " sum "), ("\\int", " integral "), ("\\prod", " product "), ("\\infty", " infinity "),
            ("\\leq", " less than or equal to "), ("\\geq", " greater than or equal to "), ("\\neq", " not equal to "),
            ("\\to", " goes to "), ("\\cdot", " times "), ("\\times", " times "), ("\\pm", " plus or minus "), ("=", " equals "),
            ("+", " plus "), ("-", " minus "), ("\\lim", " limit "), ("\\partial", " partial "), ("\\in", " in "),
        ]
        for (a, b) in replacements { text = text.replacingOccurrences(of: a, with: b) }
        var out = ""
        var skipping = false
        for ch in text {
            if ch == "\\" {
                skipping = true
                out.append(" ")
                continue
            }
            if skipping, !ch.isLetter { skipping = false }
            if ch == "{" || ch == "}" || ch == "&" { out.append(" ") } else { out.append(ch) }
        }
        let words = out.split(separator: " ").joined(separator: " ")
        return words.isEmpty ? "Empty equation" : "Equation: " + words
    }
}
