import Foundation

/// Named caption looks agents and people can pick. A preset sets how the text looks and
/// where it sits; how cues are split (`maxWords`, `maxDuration`) and top or bottom are kept.
nonisolated enum CaptionPreset: String, Codable, Sendable, CaseIterable {
    /// White, semibold, soft shadow.
    case clean
    /// Heavy white text with an outline; the spoken word turns yellow.
    case boldHighlight
    /// Semibold text on a dark rounded box.
    case boxed
    /// Words turn yellow as they're spoken and stay lit.
    case karaoke
    /// Small, light and quiet.
    case minimal

    var title: String {
        switch self {
        case .clean: "Clean"
        case .boldHighlight: "Bold Highlight"
        case .boxed: "Boxed"
        case .karaoke: "Karaoke"
        case .minimal: "Minimal"
        }
    }

    func apply(to style: inout CaptionStyle) {
        let yellow = RGBA(red: 1, green: 0.84, blue: 0.04)
        var text = TextStyle()
        text.alignment = .center
        style.highlight = nil
        style.highlightSpoken = nil
        switch self {
        case .clean:
            text.weight = .semibold
            text.size = 0.05
            text.shadow = TextShadow()
            style.margin = 0.08
        case .boldHighlight:
            text.weight = .heavy
            text.size = 0.062
            text.stroke = TextStroke(color: .black, width: 0.08)
            text.shadow = TextShadow()
            style.highlight = yellow
            style.margin = 0.12
        case .boxed:
            text.weight = .semibold
            text.size = 0.045
            text.box = TextBox(color: RGBA(red: 0, green: 0, blue: 0, alpha: 0.65), padding: 0.3, cornerRadius: 0.25)
            style.margin = 0.08
        case .karaoke:
            text.weight = .bold
            text.size = 0.056
            text.stroke = TextStroke(color: .black, width: 0.06)
            text.shadow = TextShadow()
            style.highlight = yellow
            style.highlightSpoken = true
            style.margin = 0.1
        case .minimal:
            text.weight = .regular
            text.size = 0.038
            text.color = RGBA(red: 1, green: 1, blue: 1, alpha: 0.92)
            text.shadow = TextShadow(color: RGBA(red: 0, green: 0, blue: 0, alpha: 0.45), radius: 0.15, offset: Vec2(x: 0, y: 0.04))
            style.margin = 0.06
        }
        text.fontName = style.text.fontName
        style.text = text
        style.preset = rawValue
    }
}
