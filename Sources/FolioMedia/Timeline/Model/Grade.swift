import Foundation

// Colour and sound settings a colourist or mixer sets: a primary/secondary grade, how log
// footage is read, and EQ. Data only; `Render/GradeCube`, `Render/LogColor` and
// `Analysis/AudioEQ` turn them into pixels and samples.

/// Red, green and blue amounts for one colour wheel or control.
nonisolated struct ColorTriple: Codable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double

    init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(_ all: Double) { self.init(all, all, all) }

    subscript(_ channel: Int) -> Double { channel == 0 ? red : channel == 1 ? green : blue }
}

/// A point on a curve; both axes 0…1 (display-encoded).
nonisolated struct CurvePoint: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
}

/// A secondary: hue vs hue, saturation and luminance for one band of hues ("make the skies
/// deeper", "pull the greens toward teal"). Neutral greys are left alone.
nonisolated struct HueAdjustment: Codable, Hashable, Sendable {
    /// Centre of the band, degrees (0 red, 30 orange, 60 yellow, 120 green, 180 cyan, 240 blue, 300 magenta).
    var hue: Double
    /// Full width of the band in degrees; it fades out smoothly at the edges.
    var width = 60.0
    /// Degrees to rotate the band's hue.
    var hueShift = 0.0
    /// Multiplies the band's saturation.
    var saturation = 1.0
    /// Added to the band's brightness, −1…1.
    var luminance = 0.0
}

/// Curves a colourist draws against hue or brightness. Every point is [x, y] in 0…1 and 0.5
/// is "no change" on the y axis. Hue curves wrap around (x is hue / 360); an empty curve does nothing.
///
/// - `hueVsHue`: y 0.5 ± 0.5 turns that hue by up to ±180°.
/// - `hueVsSat`: y 0.5 keeps saturation, 1 doubles it, 0 removes it.
/// - `hueVsLum`: y 0.5 ± 0.5 darkens or lightens by up to 0.5.
/// - `lumVsSat`: like hueVsSat, but x is the pixel's brightness.
nonisolated struct HueCurves: Codable, Hashable, Sendable {
    var hueVsHue: [CurvePoint] = []
    var hueVsSat: [CurvePoint] = []
    var hueVsLum: [CurvePoint] = []
    var lumVsSat: [CurvePoint] = []

    var isNeutral: Bool { self == HueCurves() }
}

/// A colourist's grade on display-encoded values, like a creative LUT. Compiled into one 3D
/// LUT per distinct value, so any number of controls costs one lookup per pixel.
///
/// Order: offset, lift and gain, gamma, contrast around `pivot`, curves (master then per
/// channel), saturation, then each hue secondary.
nonisolated struct Grade: Codable, Hashable, Sendable {
    /// Added everywhere (Resolve's offset wheel).
    var offset = ColorTriple(0)
    /// Raises (or lowers) the blacks, fading to nothing at white.
    var lift = ColorTriple(0)
    /// Midtones: above 1 brightens.
    var gamma = ColorTriple(1)
    /// Multiplies the whites, fading to nothing at black.
    var gain = ColorTriple(1)
    var contrast = 1.0
    /// Contrast pivots here; 0.435 is 18 % grey in Rec.709.
    var pivot = 0.435
    var saturation = 1.0
    /// Empty is a straight line.
    var curve: [CurvePoint] = []
    var redCurve: [CurvePoint] = []
    var greenCurve: [CurvePoint] = []
    var blueCurve: [CurvePoint] = []
    var secondaries: [HueAdjustment] = []
    /// Hue and luminance curves (nil is none); applied after the secondaries.
    var hueCurves: HueCurves?

    var isNeutral: Bool { self == Grade() }
}

/// How to read footage shot in a log profile. Set on the source, so every clip of it agrees.
nonisolated struct LogInput: Codable, Hashable, Sendable {
    enum Profile: String, Codable, Sendable, CaseIterable {
        /// iPhone 15 Pro and later: Rec.2020 primaries, Apple's log curve.
        case appleLog
    }

    enum Conversion: String, Codable, Sendable, CaseIterable {
        /// To the project's colour space with a filmic highlight roll-off (the default).
        case toneMapped
        /// No conversion: the flat log picture, for a LUT made for this log profile.
        case none
    }

    var profile = Profile.appleLog
    var conversion = Conversion.toneMapped
    /// Stops of exposure, applied in scene light before the roll-off (cleaner than after).
    var exposure = 0.0
}

/// One band of a parametric EQ.
nonisolated struct EQBand: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case peak, lowShelf, highShelf, highPass, lowPass
    }

    var kind: Kind
    /// Hz.
    var frequency: Double
    /// dB; ignored by the passes.
    var gain = 0.0
    /// Quality factor; 0.707 is a gentle, flat-topped band.
    var q = 0.707
}
