public import AppKit

/// Syntax and chrome colors as light/dark hex pairs, shared by the editor (``CodeTheme``)
/// and the preview's CSS so code looks the same in both.
///
/// Built from Hero tokens. Each syntax hue is a Hero accent/status hue, darkened in light
/// mode and lightened in dark mode until it reaches 4.5:1 on `Hero.surface`:
/// keywords = `accentSoftForeground`, types = `dangerSoftForeground`, strings = `success`,
/// numbers/literals/attributes = `warning`, comments = `muted`. Functions and plain words
/// keep the text color. Five hues is the whole palette.
public nonisolated enum SyntaxPalette {
    public struct Pair: Sendable { public let light: UInt32; public let dark: UInt32 }

    public static let background = Pair(light: 0xFFFFFF, dark: 0x18181B)  // Hero.surface
    public static let foreground = Pair(light: 0x18181B, dark: 0xFCFCFC)  // Hero.foreground
    public static let muted = Pair(light: 0x71717A, dark: 0x9F9FA9)  // Hero.muted
    public static let border = Pair(light: 0xDEDEE0, dark: 0x28282C)  // Hero.border
    public static let codeBackground = Pair(light: 0xF4F4F5, dark: 0x232325)  // between surface and surfaceSecondary
    public static let accent = Pair(light: 0x0485F7, dark: 0x0485F7)  // Hero.accent

    public static let keyword = Pair(light: 0x1E63AE, dark: 0x61A8FB)
    public static let type = Pair(light: 0xA43433, dark: 0xEB7872)
    public static let string = Pair(light: 0x177A3E, dark: 0x5BD48C)
    public static let number = Pair(light: 0x9A5B00, dark: 0xF7B750)

    /// `nil` = draw in the text color.
    static func pair(for kind: TokenKind) -> Pair? {
        switch kind {
        case .keyword, .tag, .heading, .property: keyword
        case .type, .variable: type
        case .string, .code: string
        case .number, .literal, .attribute: number
        case .comment, .punctuation: muted
        case .link: keyword
        case .function, .emphasis: nil
        }
    }

    static func css(_ value: UInt32) -> String { "#" + String(format: "%06X", value) }
}

/// AppKit colors for the editor. Dynamic, so they follow light/dark without redrawing logic.
public nonisolated enum CodeTheme {
    public static let background = color(SyntaxPalette.background)
    public static let foreground = color(SyntaxPalette.foreground)
    public static let muted = color(SyntaxPalette.muted)
    public static let accent = color(SyntaxPalette.accent)
    /// A whisper of the text color, so the caret line reads without competing with selection.
    public static let currentLine = NSColor(name: nil) { appearance in
        appearance.isDark ? NSColor(white: 1, alpha: 0.045) : NSColor(white: 0, alpha: 0.035)
    }
    /// Hero.accentSoft: 15 % accent in light mode, a bit stronger in dark so it reads on #18181B.
    public static let selection = NSColor(name: nil) { appearance in
        NSColor(srgbRed: 0x04 / 255, green: 0x85 / 255, blue: 0xF7 / 255, alpha: appearance.isDark ? 0.32 : 0.2)
    }
    public static let bracket = NSColor(name: nil) { appearance in
        NSColor(srgbRed: 0x04 / 255, green: 0x85 / 255, blue: 0xF7 / 255, alpha: appearance.isDark ? 0.35 : 0.22)
    }
    public static let invisible = NSColor(name: nil) { appearance in
        hex(appearance.isDark ? SyntaxPalette.muted.dark : SyntaxPalette.muted.light).withAlphaComponent(0.55)
    }

    private static let kindColors: [TokenKind: NSColor] = Dictionary(
        uniqueKeysWithValues: TokenKind.allCases.compactMap { kind in
            SyntaxPalette.pair(for: kind).map { (kind, color($0)) }
        })

    static func color(for kind: TokenKind) -> NSColor? { kindColors[kind] }

    public static func color(_ pair: SyntaxPalette.Pair) -> NSColor {
        NSColor(name: nil) { appearance in hex(appearance.isDark ? pair.dark : pair.light) }
    }

    private static func hex(_ value: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255,
            alpha: 1)
    }
}

nonisolated extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}
