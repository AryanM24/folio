import CoreGraphics
import Foundation

/// Every change the user made to an image, as plain data.
///
/// The editor never mutates pixels. It keeps the decoded original in memory and this
/// recipe next to it, and ``RenderPipeline`` turns the pair into pixels on demand: at
/// screen size for the live preview, at full size when saving. Because each save
/// re-renders from the original, autosaving a JPEG ten times costs one generation of
/// compression, not ten.
///
/// The recipe is a value type, so undo is "put the previous recipe back".
nonisolated struct EditRecipe: Codable, Equatable, Sendable {
    /// Bumped when the encoding changes. Older sessions decode with defaults for the
    /// fields they lack; sessions from a newer Folio are ignored (the file itself still
    /// opens as-is). 2 = 0.3: tone, layers, guides, RAW, HDR, perspective.
    static let version = 2

    // MARK: Geometry

    /// Crop in unit coordinates of the rotated and straightened canvas, top-left origin.
    var crop = EditRecipe.fullCrop
    /// Clockwise quarter turns, 0…3.
    var quarterTurns = 0
    /// Fine rotation in degrees, −45…45. The image is scaled up so no empty corners show.
    var straighten = 0.0
    var flipHorizontal = false
    var flipVertical = false
    /// Final pixel size after cropping, or `nil` to keep the cropped size.
    var resize: PixelSize?

    // MARK: Tone and color

    var adjustments = Adjustments()
    /// Filters suggested by `CIImage.autoAdjustmentFilters`, frozen as data so the
    /// preview, the saved file and a reopened session all agree. `nil` means off.
    var autoEnhance: [FilterSpec]?
    var filter: FilterPreset?
    /// How much of the filter to mix in, 0…1.
    var filterStrength = 1.0

    // MARK: Content

    /// Cut the subject out (Vision foreground mask); the background becomes transparent.
    var removeBackground = false
    var markup: [MarkupItem] = []

    // MARK: 0.3 (version 2)

    /// Curves, levels, HSL, color balance, LUT… on the base image, after `adjustments`.
    var tone = ToneSpec()
    /// Above the developed original, bottom → top, in source pixels. Rendered before
    /// geometry, so crop and rotation apply to the whole document.
    var layers: [Layer] = []
    /// Ruler guides. They don't change pixels.
    var guides: [Guide] = []
    /// Camera RAW development, or `nil` for the file's default rendering.
    var raw: RAWSettings?
    var hdr: HDRPolicy = .keepIfPresent
    /// Perspective correction: these corners (unit coordinates of the oriented source,
    /// top-left origin) become the canvas rectangle. Applied before flips and turns.
    var perspective: Quad?
    /// Image › Canvas Size: transparent space added around the crop, in cropped pixels
    /// (before resize). `nil` = none. Shrinking the canvas crops instead.
    var canvasMargins: CanvasMargins?

    // MARK: Saving

    /// Drop EXIF, GPS, IPTC and XMP when writing the file.
    var stripMetadata = false

    static let fullCrop = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// True when saving would produce the original file unchanged.
    var isIdentity: Bool { self == EditRecipe() }

    /// False when only pixel-free settings (metadata stripping, guides) differ.
    var changesPixels: Bool {
        var copy = self
        copy.stripMetadata = false
        copy.guides = []
        return copy != EditRecipe()
    }

    /// The recipe with tone, color, filter and cut-out kept but geometry reset.
    /// Used for the crop view, which shows the whole canvas.
    var withoutCrop: EditRecipe {
        var copy = self
        copy.crop = Self.fullCrop
        copy.resize = nil
        copy.canvasMargins = nil
        return copy
    }

    /// Normalizes values that have several spellings, so equality means "same output".
    mutating func normalize() {
        quarterTurns = ((quarterTurns % 4) + 4) % 4
        straighten = min(45, max(-45, straighten))
        filterStrength = min(1, max(0, filterStrength))
        crop = crop.standardized.intersection(Self.fullCrop)
        if crop.isNull || crop.width <= 0 || crop.height <= 0 { crop = Self.fullCrop }
        tone.normalize()
        if canvasMargins?.isZero == true { canvasMargins = nil }
    }
}

// MARK: - Decoding older sessions

nonisolated extension EditRecipe {
    /// Every field is optional on decode, so a version 1 session (no tone, layers…)
    /// opens with defaults for what it lacks.
    init(from decoder: any Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            try c.decodeIfPresent(T.self, forKey: key) ?? fallback
        }
        crop = try value(.crop, crop)
        quarterTurns = try value(.quarterTurns, quarterTurns)
        straighten = try value(.straighten, straighten)
        flipHorizontal = try value(.flipHorizontal, flipHorizontal)
        flipVertical = try value(.flipVertical, flipVertical)
        resize = try c.decodeIfPresent(PixelSize.self, forKey: .resize)
        adjustments = try value(.adjustments, adjustments)
        autoEnhance = try c.decodeIfPresent([FilterSpec].self, forKey: .autoEnhance)
        filter = try c.decodeIfPresent(FilterPreset.self, forKey: .filter)
        filterStrength = try value(.filterStrength, filterStrength)
        removeBackground = try value(.removeBackground, removeBackground)
        markup = try value(.markup, markup)
        stripMetadata = try value(.stripMetadata, stripMetadata)
        tone = try value(.tone, tone)
        layers = try value(.layers, layers)
        guides = try value(.guides, guides)
        raw = try c.decodeIfPresent(RAWSettings.self, forKey: .raw)
        hdr = try value(.hdr, hdr)
        perspective = try c.decodeIfPresent(Quad.self, forKey: .perspective)
        canvasMargins = try c.decodeIfPresent(CanvasMargins.self, forKey: .canvasMargins)
    }
}

// MARK: - Geometry edits in screen terms

nonisolated extension EditRecipe {
    /// Turn 90° clockwise as the user sees it, carrying the crop along.
    mutating func rotateClockwise() {
        quarterTurns = (quarterTurns + 1) % 4
        crop = CropMath.rotatedClockwise(crop)
        canvasMargins = canvasMargins.map { CanvasMargins(top: $0.left, left: $0.bottom, bottom: $0.right, right: $0.top) }
        if let size = resize { resize = PixelSize(width: size.height, height: size.width) }
    }

    mutating func rotateCounterclockwise() {
        for _ in 0..<3 { rotateClockwise() }
    }

    /// Mirror left-right on screen. Flips are stored in source space (applied before
    /// the quarter turns), so after an odd number of turns a screen-horizontal flip is
    /// a source-vertical one. Mirroring also mirrors the straighten angle and the crop.
    mutating func flipHorizontallyOnScreen() {
        if quarterTurns % 2 == 0 { flipHorizontal.toggle() } else { flipVertical.toggle() }
        straighten = -straighten
        crop = CropMath.flippedHorizontally(crop)
        canvasMargins = canvasMargins.map { CanvasMargins(top: $0.top, left: $0.right, bottom: $0.bottom, right: $0.left) }
    }

    mutating func flipVerticallyOnScreen() {
        if quarterTurns % 2 == 0 { flipVertical.toggle() } else { flipHorizontal.toggle() }
        straighten = -straighten
        crop = CropMath.flippedVertically(crop)
        canvasMargins = canvasMargins.map { CanvasMargins(top: $0.bottom, left: $0.left, bottom: $0.top, right: $0.right) }
    }
}

/// Space around the picture, in whole pixels.
nonisolated struct CanvasMargins: Codable, Equatable, Sendable {
    var top = 0.0
    var left = 0.0
    var bottom = 0.0
    var right = 0.0
    var isZero: Bool { top == 0 && left == 0 && bottom == 0 && right == 0 }
}

/// A pixel size that encodes as integers.
nonisolated struct PixelSize: Codable, Equatable, Hashable, Sendable {
    var width: Int
    var height: Int

    init(width: Int, height: Int) {
        self.width = max(1, width)
        self.height = max(1, height)
    }

    init(_ size: CGSize) {
        self.init(width: Int(size.width.rounded()), height: Int(size.height.rounded()))
    }

    var cgSize: CGSize { CGSize(width: width, height: height) }

    /// The largest size with the same aspect ratio whose long edge is at most `maxEdge`.
    /// Never enlarges.
    func fitting(maxEdge: Int) -> PixelSize {
        let long = max(width, height)
        guard long > maxEdge, maxEdge > 0 else { return self }
        let scale = Double(maxEdge) / Double(long)
        return PixelSize(width: Int((Double(width) * scale).rounded()), height: Int((Double(height) * scale).rounded()))
    }

    /// This size scaled by `percent` (100 = unchanged).
    func scaled(percent: Double) -> PixelSize {
        PixelSize(width: Int((Double(width) * percent / 100).rounded()), height: Int((Double(height) * percent / 100).rounded()))
    }
}

/// A Core Image filter and its scalar/vector inputs, so auto-enhance can be stored.
nonisolated struct FilterSpec: Codable, Equatable, Sendable {
    var name: String
    var numbers: [String: Double] = [:]
    var vectors: [String: [Double]] = [:]
}

/// A ruler guide at `position` source pixels from the top (horizontal) or left (vertical).
nonisolated struct Guide: Codable, Equatable, Sendable, Identifiable {
    nonisolated enum Axis: String, Codable, Sendable, CaseIterable { case horizontal, vertical }
    var id = UUID()
    var axis: Axis
    var position: Double
}

/// What to do with an HDR (gain-map or EDR) source when rendering and saving.
nonisolated enum HDRPolicy: String, Codable, Sendable, CaseIterable {
    /// Keep the extended range (gain map on save) when the source has it.
    case keepIfPresent
    /// Tone-map to SDR.
    case toneMapToSDR
}

/// `CIRAWFilter` settings. `nil` means the camera's default; controls the file doesn't
/// support (`is…Supported`) are ignored.
nonisolated struct RAWSettings: Codable, Equatable, Sendable {
    /// Pinned on first develop so an OS update never changes the rendering.
    var decoderVersion: String?
    /// EV, −4…4.
    var exposure = 0.0
    /// Kelvin and tint of the scene's neutral; `nil` = as shot.
    var temperature: Double?
    var tint: Double?
    /// 0…1: the camera's tone curve ("boost").
    var boost = 1.0
    var shadowBoost: Double?
    var contrast: Double?
    var detail: Double?
    var sharpness: Double?
    var localToneMap: Double?
    var luminanceNoiseReduction: Double?
    var colorNoiseReduction: Double?
    var moireReduction: Double?
    /// 0…2: how much of the sensor's headroom becomes HDR.
    var extendedDynamicRange = 0.0
    var highlightRecovery: Bool?
    var lensCorrection: Bool?
}
