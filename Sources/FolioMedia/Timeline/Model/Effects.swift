import Foundation

// What a clip looks like, as data. Nothing here renders: `Timeline/Render` maps each case
// to a Core Image chain, in the order the list holds them.

/// One entry in a clip's effect stack. The stack applies top to bottom.
nonisolated struct Effect: Codable, Equatable, Sendable, Identifiable {
    var id = EffectID()
    var isEnabled = true
    var kind: EffectKind
    /// Masks (of the clip, targeting effects) that limit this effect: it shows where they
    /// cover, and the picture shows through elsewhere. `nil` applies it everywhere.
    var maskIDs: [MaskID]?

    init(_ kind: EffectKind) { self.kind = kind }
}

nonisolated enum EffectKind: Codable, Equatable, Sendable {
    /// Exposure, contrast, saturation, white balance… Auto-enhance stores its result here,
    /// computed once per clip, because computing it per frame flickers.
    case color(ColorAdjustments)
    case look(Look, intensity: Double = 1)
    /// A `.cube` file, referenced like media (path + bookmark), never copied in.
    case lut(LUTReference)
    /// Lift, gamma, gain, curves and hue secondaries, compiled to one LUT.
    case grade(Grade)
    case vignette(intensity: Double = 1, radius: Double = 1)
    case sharpen(amount: Double = 0.4)
    /// Gaussian blur radius as a fraction of the frame height.
    case blur(radius: Double = 0.01)
    case grain(amount: Double = 0.3)
    case chromaKey(ChromaKey)
    /// Cut out people or any subject (Vision masks, cached per source by the analysis pass).
    case removeBackground(BackgroundSubject)
    /// Blur, pixelate or cover regions; each can follow a tracked face.
    case redact([RedactRegion])
    /// 0…1. The analysis pass caches the smoothed camera path; this is how strongly to use it.
    case stabilize(strength: Double = 0.7)
    case denoise(strength: Double = 0.5)
    /// Bars to a wider (or taller) shape, e.g. 2.39 for scope. Usually a project effect.
    case letterbox(aspect: Double, color: RGBA = .black)
    /// Glow, posterize, pixelate, halftone, VHS, chromatic aberration, mirror, invert,
    /// black and white, edges, noise reduction and the luma key.
    case stylize(StyleEffect)
}

/// A stylised look or keyer with up to four numbers. What they mean per kind:
///
/// - `glow`: amount = strength, size = radius.
/// - `posterize`: amount = 0 (32 levels) … 1 (2 levels).
/// - `pixelate`: size = block size.
/// - `halftone`: amount = sharpness, size = dot size, angle = screen angle.
/// - `vhs`: amount = how worn (colour bleed, scanlines, noise), size = scanline density.
/// - `chromaticAberration`: amount = fringe width, angle = direction of the split.
/// - `mirror`: `option` horizontal | vertical | quad, amount = where the seam sits (0.5 is the middle).
/// - `invert`: amount = mix with the original.
/// - `blackAndWhite`: amount = mix, `option` = filter (none | red | yellow | green | blue).
/// - `edge`: amount = strength, `option` = overlay to draw the lines over the picture.
/// - `noiseReduction`: amount = noise level, size = sharpness kept.
/// - `lumaKey`: amount = brightness cutoff, size = softness, `option` = dark (keys out darks, default) | bright.
nonisolated struct StyleEffect: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case glow, posterize, pixelate, halftone, vhs, chromaticAberration, mirror, invert, blackAndWhite, edge, noiseReduction, lumaKey
    }

    var kind: Kind
    var amount = 0.5
    var size = 0.5
    var angle = 0.0
    var option: String?

    init(_ kind: Kind, amount: Double? = nil, size: Double? = nil, angle: Double? = nil, option: String? = nil) {
        self.kind = kind
        self.amount = amount ?? kind.defaults.amount
        self.size = size ?? kind.defaults.size
        self.angle = angle ?? kind.defaults.angle
        self.option = option
    }
}

nonisolated extension StyleEffect.Kind {
    /// The values `option` can take (none: the kind has no choice).
    var options: [String] {
        switch self {
        case .mirror: ["horizontal", "vertical", "quad"]
        case .blackAndWhite: ["none", "red", "yellow", "green", "blue"]
        case .edge: ["lines", "overlay"]
        case .lumaKey: ["dark", "bright"]
        default: []
        }
    }

    var defaults: (amount: Double, size: Double, angle: Double) {
        switch self {
        case .glow: (0.6, 0.4, 0)
        case .posterize: (0.7, 0.5, 0)
        case .pixelate: (0.5, 0.3, 0)
        case .halftone: (0.7, 0.4, 45)
        case .vhs: (0.5, 0.5, 0)
        case .chromaticAberration: (0.4, 0.5, 0)
        case .mirror: (0.5, 0.5, 0)
        case .invert: (1, 0.5, 0)
        case .blackAndWhite: (1, 0.5, 0)
        case .edge: (0.5, 0.5, 0)
        case .noiseReduction: (0.5, 0.4, 0)
        case .lumaKey: (0.1, 0.1, 0)
        }
    }
}

/// Neutral values leave the picture untouched. The render order is fixed:
/// exposure, white balance, highlights/shadows, contrast/saturation, vibrance.
nonisolated struct ColorAdjustments: Codable, Equatable, Sendable {
    /// EV stops.
    var exposure = 0.0
    var contrast = 1.0
    var saturation = 1.0
    var vibrance = 0.0
    /// Kelvin of the light the footage was shot under; 6500 is neutral.
    var temperature = 6500.0
    var tint = 0.0
    /// 1 leaves highlights alone, lower recovers them.
    var highlights = 1.0
    /// 0 leaves shadows alone, higher lifts them.
    var shadows = 0.0

    var isNeutral: Bool { self == ColorAdjustments() }
}

/// Built-in looks (Core Image photo effects and sepia).
nonisolated enum Look: String, Codable, Sendable, CaseIterable {
    case mono, noir, tonal, chrome, fade, instant, process, transfer, sepia
}

nonisolated struct LUTReference: Codable, Equatable, Sendable {
    var name: String
    var path: String
    var bookmark: Data?
    /// Set in a project package; see `MediaSource.relativePath`.
    var relativePath: String?
    /// Mix with the original, 0…1.
    var intensity = 1.0
}

nonisolated struct ChromaKey: Codable, Equatable, Sendable {
    var color = RGBA.green
    /// How far from `color` still counts as background, 0…1.
    var tolerance = 0.2
    var softness = 0.1
    var spillSuppression = 0.5
}

nonisolated enum BackgroundSubject: String, Codable, Sendable {
    /// Person segmentation. It also fires on animals, so the subject mode exists.
    case people
    /// Any foreground subject.
    case subject
}

nonisolated struct RedactRegion: Codable, Equatable, Sendable, Identifiable {
    enum Style: String, Codable, Sendable { case blur, pixelate, fill }

    var id = UUID()
    /// Where the region is, per frame (clip offsets).
    var rect: Keyframed<Rect>
    var style = Style.blur
    var amount = 0.5
    var fill = RGBA.black
    /// Keyframes came from the face tracker; editing one by hand clears it.
    var isTracked = false
}

// MARK: - Titles

nonisolated struct Title: Codable, Equatable, Sendable {
    var text: String
    var style = TextStyle()
    var animationIn = TitleAnimation.none
    var animationOut = TitleAnimation.none
    /// Length of each animation.
    var animationDuration = Time(value: 1, timescale: 2)
}

nonisolated enum TitleAnimation: String, Codable, Sendable, CaseIterable {
    case none, fade, slideUp, slideDown, scale, typewriter
    /// Words appear one after another.
    case wordByWord
    /// Grows past full size and settles.
    case pop
    case blurIn
    case slideLeft, slideRight
}

/// Text styling shared by titles and captions. Sizes are fractions of the canvas height,
/// so a title looks the same on a 720p preview and a 4K export.
nonisolated struct TextStyle: Codable, Equatable, Sendable {
    enum Weight: String, Codable, Sendable, CaseIterable { case regular, medium, semibold, bold, heavy }
    enum Alignment: String, Codable, Sendable { case leading, center, trailing }

    /// PostScript or family name; `nil` is the system font.
    var fontName: String?
    var weight = Weight.bold
    var size = 0.07
    var color = RGBA.white
    var alignment = Alignment.center
    var lineSpacing = 0.0
    var letterSpacing = 0.0
    var stroke: TextStroke?
    var shadow: TextShadow?
    var box: TextBox?
    /// Fills the letters with a gradient instead of `color` (stroke and shadow are unchanged).
    var gradient: TextGradient?
}

nonisolated struct TextGradient: Codable, Equatable, Sendable {
    var from = RGBA.white
    var to = RGBA(red: 1, green: 0.8, blue: 0.2)
    /// Degrees; 90 runs top to bottom, 0 left to right.
    var angle = 90.0
}

nonisolated struct TextStroke: Codable, Equatable, Sendable {
    var color = RGBA.black
    /// Fraction of the font size.
    var width = 0.06
}

nonisolated struct TextShadow: Codable, Equatable, Sendable {
    var color = RGBA(red: 0, green: 0, blue: 0, alpha: 0.6)
    /// Fractions of the font size.
    var radius = 0.1
    var offset = Vec2(x: 0, y: 0.05)
}

/// A filled box behind the text.
nonisolated struct TextBox: Codable, Equatable, Sendable {
    var color = RGBA(red: 0, green: 0, blue: 0, alpha: 0.6)
    /// Fractions of the font size.
    var padding = 0.3
    var cornerRadius = 0.2
}

// MARK: - Transitions

/// A transition centred on a cut. It uses media beyond each clip's edges (handles), so it
/// never changes the timeline's length. Between two butted clips it lives on the right
/// clip's `transitionIn`; with nothing butted, `transitionIn`/`transitionOut` fade the clip
/// from or to the layers below (black on the primary track).
nonisolated struct ClipTransition: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case dissolve
        case fadeThroughBlack, fadeThroughWhite
        case wipe, slide, push, zoom
        case bars, copyMachine, pageCurl, ripple, flash, accordion, mod
    }
    enum Direction: String, Codable, Sendable, CaseIterable { case left, right, up, down }

    var kind = Kind.dissolve
    var duration: Time
    /// For wipes, slides, pushes and bars.
    var direction = Direction.left
}
