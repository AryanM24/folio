public import AppKit
import FolioKit

/// Markdown to a typeset, paginated PDF, fast enough for an agent to call inline.
///
/// No WebKit and no print system: Foundation's Markdown parser feeds an attributed string,
/// TextKit 1 lays it out into one text container per page (it handles `NSTextTable` tables,
/// hyphenation and text blocks), and the pages are drawn straight into a `CGContext` PDF.
/// That runs on any thread and renders a five-page report in tens of milliseconds.
public nonisolated enum DesignedPDF {
    public enum Theme: String, CaseIterable, Sendable {
        case report, memo, letter, resume, invoice
    }

    public enum Paper: String, CaseIterable, Sendable {
        case letter, a4

        var size: CGSize { self == .letter ? CGSize(width: 612, height: 792) : CGSize(width: 595.28, height: 841.89) }
    }

    /// Anything left nil comes from the Markdown's front matter, then the theme's default.
    public struct Options: Sendable {
        public var theme: Theme?
        public var paper: Paper?
        public var title: String?
        public var subtitle: String?
        public var author: String?
        public var date: String?
        public var cover: Bool?
        /// The folder relative image paths resolve against.
        public var baseURL: URL?
        /// Whether a local image may be read (the agent's folder rules). Remote images are never fetched.
        public var allowImage: @Sendable (URL) -> Bool = { _ in true }

        public init() {}
    }

    public struct Output: Sendable {
        public let data: Data
        public let pages: Int
        public let title: String?
        public let warnings: [String]
    }

    /// Loads the fonts and the text system once, so a long-lived process's first real PDF is warm.
    public static func warmUp() {
        _ = try? render(markdown: "# Warm\n\nBody *text* and `code`.\n\n| A | B |\n|---|--:|\n| x | 1 |\n\n```\nlet x = 1\n```\n")
    }

    public static func render(markdown: String, options: Options = Options()) throws -> Output {
        let (front, body) = FrontMatter.split(markdown)
        var resolved = options
        resolved.theme = options.theme ?? front.value("theme").flatMap(Theme.init(rawValue:)) ?? .report
        resolved.paper = options.paper ?? front.value("paper").flatMap(Paper.init(rawValue:)) ?? .letter
        resolved.title = options.title ?? front.value("title")
        resolved.subtitle = options.subtitle ?? front.value("subtitle")
        resolved.author = options.author ?? front.value("author")
        resolved.date = options.date ?? front.value("date")
        // Relative image paths resolve inside the folder, with or without a trailing slash.
        resolved.baseURL = options.baseURL.map { URL(filePath: $0.path(percentEncoded: false), directoryHint: .isDirectory) }
        resolved.cover = options.cover ?? front.value("cover").map { ["true", "yes", "1"].contains($0.lowercased()) } ?? false
        let style = Style(resolved.theme ?? .report)
        var builder = Builder(style: style, options: resolved, fields: front.extraFields, paper: resolved.paper ?? .letter)
        let text = try builder.build(body)
        return try Typesetter(style: style, paper: resolved.paper ?? .letter, options: builder.options, text: text).pdf(
            warnings: builder.warnings)
    }
}

// MARK: - Front matter

/// `---` YAML-style `key: value` lines at the top. Only flat strings; anything else is ignored.
nonisolated struct FrontMatter {
    var pairs: [(String, String)] = []

    static let reserved: Set<String> = ["theme", "paper", "title", "subtitle", "author", "date", "cover"]

    func value(_ key: String) -> String? { pairs.first { $0.0 == key }?.1 }

    /// The keys a theme shows as a details grid (memo To/From, invoice Number/Due…), in order.
    var extraFields: [(String, String)] { pairs.filter { !Self.reserved.contains($0.0) } }

    static func split(_ markdown: String) -> (FrontMatter, String) {
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
            let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return (FrontMatter(), markdown) }
        var front = FrontMatter()
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            guard !key.isEmpty, !value.isEmpty else { continue }
            front.pairs.append((key, value))
        }
        return (front, lines[(end + 1)...].joined(separator: "\n"))
    }
}

// MARK: - Theme

/// One theme's type, spacing and color. Sizes are points; leading is a multiple of the size.
nonisolated struct Style {
    enum Family { case charter, iowan, avenir, system }

    let theme: DesignedPDF.Theme
    var bodyFamily: Family = .charter
    var headingFamily: Family = .system
    var bodySize: CGFloat = 10.5
    var leading: CGFloat = 1.45
    /// h1…h4.
    var headings: [CGFloat] = [19, 14.5, 12, 10.5]
    var codeSize: CGFloat = 8.6
    /// top, side, bottom.
    var margins: (top: CGFloat, side: CGFloat, bottom: CGFloat) = (72, 84, 72)
    var ink = NSColor(srgbRed: 0.10, green: 0.10, blue: 0.11, alpha: 1)
    var muted = NSColor(srgbRed: 0.42, green: 0.42, blue: 0.44, alpha: 1)
    var rule = NSColor(srgbRed: 0.84, green: 0.84, blue: 0.85, alpha: 1)
    var accent = NSColor(srgbRed: 0.13, green: 0.26, blue: 0.43, alpha: 1)
    var codeBackground = NSColor(srgbRed: 0.965, green: 0.965, blue: 0.957, alpha: 1)
    /// Headings in the body family (letters) rather than a contrasting sans.
    var runningHeader = true
    /// Page numbers start on page 2 (letters, résumés).
    var numberFirstPage = true
    /// A rule under h2 (résumé sections).
    var ruleUnderH2 = false
    /// Hyphenation: 0 off … 1 eager.
    var hyphenation: Float = 0.6

    init(_ theme: DesignedPDF.Theme) {
        self.theme = theme
        switch theme {
        case .report:
            break
        case .memo:
            bodyFamily = .system
            bodySize = 10
            leading = 1.5
            headings = [16, 12.5, 10.5, 10]
            margins = (66, 78, 66)
        case .letter:
            bodyFamily = .iowan
            headingFamily = .iowan
            bodySize = 11
            leading = 1.5
            headings = [15, 12.5, 11, 11]
            margins = (90, 90, 80)
            runningHeader = false
            numberFirstPage = false
            hyphenation = 0.3
        case .resume:
            bodyFamily = .avenir
            headingFamily = .avenir
            bodySize = 9.2
            leading = 1.38
            headings = [22, 11.5, 9.8, 9.2]
            margins = (50, 58, 50)
            runningHeader = false
            numberFirstPage = false
            ruleUnderH2 = true
            hyphenation = 0
        case .invoice:
            bodyFamily = .system
            bodySize = 9.8
            leading = 1.45
            headings = [24, 12, 10.5, 9.8]
            margins = (64, 64, 64)
            runningHeader = false
        }
    }

    func body(_ size: CGFloat? = nil, bold: Bool = false, italic: Bool = false) -> NSFont {
        Self.font(bodyFamily, size ?? bodySize, weight: bold ? .bold : .regular, italic: italic)
    }

    func heading(_ size: CGFloat, weight: NSFont.Weight = .semibold) -> NSFont { Self.font(headingFamily, size, weight: weight) }

    func mono(_ size: CGFloat? = nil, bold: Bool = false) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size ?? codeSize, weight: bold ? .semibold : .regular)
    }

    /// Fonts that ship with every Mac, so output never falls back to Helvetica by surprise.
    static func font(_ family: Family, _ size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false) -> NSFont {
        let heavy = weight >= .semibold
        let name: String? =
            switch family {
            case .charter: heavy ? (italic ? "Charter-BoldItalic" : "Charter-Bold") : (italic ? "Charter-Italic" : "Charter-Roman")
            case .iowan:
                heavy
                    ? (italic ? "IowanOldStyle-BoldItalic" : "IowanOldStyle-Bold")
                    : (italic ? "IowanOldStyle-Italic" : "IowanOldStyle-Roman")
            case .avenir:
                weight >= .bold
                    ? (italic ? "AvenirNext-BoldItalic" : "AvenirNext-Bold")
                    : heavy
                        ? (italic ? "AvenirNext-DemiBoldItalic" : "AvenirNext-DemiBold")
                        : (italic ? "AvenirNext-Italic" : "AvenirNext-Regular")
            case .system: nil
            }
        if let name, let font = NSFont(name: name, size: size) { return font }
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard italic else { return base }
        return NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(.italic), size: size) ?? base
    }

    /// Same face with tabular (fixed-width) digits, so table columns line up.
    static func tabular(_ font: NSFont) -> NSFont {
        let descriptor = font.fontDescriptor.addingAttributes([
            .featureSettings: [
                [NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType, .selectorIdentifier: kMonospacedNumbersSelector]
            ]
        ])
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }
}
