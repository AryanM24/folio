import AppKit
import FolioCode

/// Problem colors: Hero's danger and warning hues, tuned to 4.5:1 on the editor surface.
enum LaTeXTheme {
    /// With Increase Contrast on, both get further from the background.
    static let error = NSColor(name: nil) { appearance in
        let more = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        return appearance.isDark
            ? NSColor(srgbRed: more ? 1.0 : 0.92, green: more ? 0.62 : 0.47, blue: more ? 0.60 : 0.45, alpha: 1)
            : NSColor(srgbRed: more ? 0.52 : 0.64, green: more ? 0.10 : 0.20, blue: more ? 0.10 : 0.20, alpha: 1)
    }
    static let warning = NSColor(name: nil) { appearance in
        let more = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        return appearance.isDark
            ? NSColor(srgbRed: 1.0, green: more ? 0.82 : 0.72, blue: more ? 0.45 : 0.31, alpha: 1)
            : NSColor(srgbRed: more ? 0.48 : 0.60, green: more ? 0.28 : 0.36, blue: 0.0, alpha: 1)
    }

    static func color(_ severity: TeXDiagnostic.Severity) -> NSColor {
        switch severity {
        case .error: error
        case .warning: warning
        case .badbox: CodeTheme.muted
        }
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}
