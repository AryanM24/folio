import Foundation

/// How a layer combines with the picture below it (Photoshop and Premiere names). Drawn with
/// Core Image's blend filters; `nil` on a transform means plain "over".
nonisolated enum BlendMode: String, Codable, Sendable, CaseIterable {
    case multiply, screen, overlay, add, softLight, hardLight, colorDodge, colorBurn, darken, lighten, difference, exclusion

    var filterName: String {
        switch self {
        case .multiply: "CIMultiplyBlendMode"
        case .screen: "CIScreenBlendMode"
        case .overlay: "CIOverlayBlendMode"
        case .add: "CIAdditionCompositing"
        case .softLight: "CISoftLightBlendMode"
        case .hardLight: "CIHardLightBlendMode"
        case .colorDodge: "CIColorDodgeBlendMode"
        case .colorBurn: "CIColorBurnBlendMode"
        case .darken: "CIDarkenBlendMode"
        case .lighten: "CILightenBlendMode"
        case .difference: "CIDifferenceBlendMode"
        case .exclusion: "CIExclusionBlendMode"
        }
    }

    var title: String {
        switch self {
        case .softLight: "Soft Light"
        case .hardLight: "Hard Light"
        case .colorDodge: "Color Dodge"
        case .colorBurn: "Color Burn"
        default: rawValue.capitalized
        }
    }
}
