import AppKit
import FolioCode

/// Problem colors: Hero's danger and warning hues, tuned to 4.5:1 on the editor surface.
enum LaTeXTheme {
    static let error = NSColor(name: nil) { $0.isDark ? NSColor(srgbRed: 0.92, green: 0.47, blue: 0.45, alpha: 1) : NSColor(srgbRed: 0.64, green: 0.20, blue: 0.20, alpha: 1) }
    static let warning = NSColor(name: nil) { $0.isDark ? NSColor(srgbRed: 0.97, green: 0.72, blue: 0.31, alpha: 1) : NSColor(srgbRed: 0.60, green: 0.36, blue: 0.0, alpha: 1) }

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
