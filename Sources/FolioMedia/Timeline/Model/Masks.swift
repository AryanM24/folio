import Foundation

// Masks on a clip: a shape (or a person the segmenter finds) that either cuts the clip's own
// picture or limits chosen effects to its inside or outside. Data only; `Render/MaskRender`
// turns one into a matte.

nonisolated enum MaskTag {}
typealias MaskID = Identifier<MaskTag>

nonisolated struct ClipMask: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case rectangle, ellipse, roundedRect, polygon
        /// Follows people (Vision person segmentation, cached per source).
        case person
        /// Follows the foreground subject.
        case subject
    }

    /// What the mask cuts.
    enum Target: String, Codable, Sendable, CaseIterable {
        /// The clip's own picture: outside the mask the layer is transparent.
        case layer
        /// Only the effects that list this mask (`Effect.maskIDs`).
        case effects
    }

    var id = MaskID()
    var name: String?
    var kind = Kind.rectangle
    /// Where the shape sits, as fractions of the frame (origin top-left, y down). Animated
    /// by keyframes, or by a tracker (`isTracked`).
    var rect = Keyframed(Rect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
    /// Rounded rectangles: fraction of the shorter side.
    var cornerRadius = 0.2
    /// Polygon vertices, 0…1 inside `rect`, so moving or tracking the rect moves the shape.
    var points: [Vec2] = []
    /// Polygon edges become smooth curves through the vertices.
    var smooth = false
    /// Soft edge: blur radius as a fraction of the frame height.
    var feather = Keyframed(0.0)
    var opacity = Keyframed(1.0)
    /// Swap inside and outside.
    var invert = false
    var target = Target.layer
    var isTracked = false
    var isEnabled = true

    /// Shapes follow `rect`; people and subjects follow the segmenter.
    var followsSegmentation: Bool { kind == .person || kind == .subject }
    var segmentationSubject: BackgroundSubject? {
        switch kind {
        case .person: .people
        case .subject: .subject
        default: nil
        }
    }
}
