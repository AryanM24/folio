import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// The stylised effects and the luma key, each a short Core Image chain. Sizes are fractions
/// of the frame height, so a look is the same at any resolution; nothing here needs a cache.
nonisolated extension EffectGraph {
    static func stylize(_ s: StyleEffect, _ image: CIImage, _ context: Context) -> CIImage {
        let e = image.extent, h = e.height
        let amount = min(1, max(0, s.amount)), size = min(1, max(0, s.size))
        switch s.kind {
        case .glow:
            return image.clampedToExtent().applyingFilter(
                "CIBloom", parameters: [kCIInputRadiusKey: max(1, size * 0.08 * h), kCIInputIntensityKey: amount * 2]
            ).cropped(to: e)
        case .posterize:
            return display(image) {
                $0.applyingFilter("CIColorPosterize", parameters: ["inputLevels": max(2, (32 - amount * 30).rounded())])
            }
        case .pixelate:
            return image.clampedToExtent().applyingFilter(
                "CIPixellate",
                parameters: [kCIInputScaleKey: max(1, size * 0.1 * h), kCIInputCenterKey: CIVector(x: e.minX, y: e.minY)]
            ).cropped(to: e)
        case .halftone:
            return image.clampedToExtent().applyingFilter(
                "CICMYKHalftone",
                parameters: [
                    kCIInputCenterKey: CIVector(x: e.midX, y: e.midY), kCIInputWidthKey: max(3, 0.005 * h + size * 0.04 * h),
                    kCIInputAngleKey: s.angle * .pi / 180, kCIInputSharpnessKey: amount, "inputGCR": 1, "inputUCR": 0.5,
                ]
            ).cropped(to: e)
        case .vhs: return vhs(image, amount: amount, density: size, time: context.time)
        case .chromaticAberration:
            let d = amount * 0.012 * h, a = s.angle * .pi / 180
            let v = CGVector(dx: cos(a) * d, dy: sin(a) * d)
            return splitChannels(image, red: v, blue: CGVector(dx: -v.dx, dy: -v.dy))
        case .mirror: return mirror(image, option: s.option ?? "horizontal", seam: amount)
        case .invert: return mix(image, display(image) { $0.applyingFilter("CIColorInvert") }, amount)
        case .blackAndWhite:
            let w: [Double] =
                switch s.option {
                case "red": [0.8, 0.2, 0]
                case "yellow": [0.55, 0.45, 0]
                case "green": [0.15, 0.8, 0.05]
                case "blue": [0.05, 0.15, 0.8]
                default: [0.2126, 0.7152, 0.0722]
                }
            let v = CIVector(x: w[0], y: w[1], z: w[2], w: 0)
            let gray = image.applyingFilter(
                "CIColorMatrix", parameters: ["inputRVector": v, "inputGVector": v, "inputBVector": v])
            return mix(image, gray, amount)
        case .edge:
            let lines = image.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: max(0.1, amount * 10)])
            return s.option == "overlay"
                ? lines.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: image]) : lines
        case .noiseReduction:
            return image.applyingFilter(
                "CINoiseReduction", parameters: ["inputNoiseLevel": amount * 0.05, kCIInputSharpnessKey: size * 2])
        case .lumaKey: return lumaKey(image, cutoff: amount, softness: max(0.001, size), keepBright: s.option != "bright")
        }
    }

    /// Runs `body` on the display-encoded picture (the working space is linear), so inverting
    /// or posterizing acts on what the eye sees.
    private static func display(_ image: CIImage, _ body: (CIImage) -> CIImage) -> CIImage {
        body(image.applyingFilter("CILinearToSRGBToneCurve")).applyingFilter("CISRGBToneCurveToLinear")
    }

    /// Clear where the picture is darker (or, with `keepBright` off, brighter) than `cutoff`,
    /// fading over `softness`. Brightness is measured on the display-encoded picture.
    static func lumaKey(_ image: CIImage, cutoff: Double, softness: Double, keepBright: Bool) -> CIImage {
        let k = keepBright ? 1 / softness : -1 / softness
        let b = keepBright ? -cutoff / softness : cutoff / softness
        let v = CIVector(x: k * 0.2126, y: k * 0.7152, z: k * 0.0722, w: 0)
        let matte = image.applyingFilter("CILinearToSRGBToneCurve").applyingFilter(
            "CIColorMatrix",
            parameters: ["inputRVector": v, "inputGVector": v, "inputBVector": v, "inputBiasVector": CIVector(x: b, y: b, z: b, w: 0)]
        ).applyingFilter("CIColorClamp")
        return image.applyingFilter(
            "CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: matte])
    }

    /// Red, green and blue shifted separately, then put back together (screen adds opaque
    /// channel images exactly).
    static func splitChannels(_ image: CIImage, red: CGVector, blue: CGVector) -> CIImage {
        let e = image.extent
        func channel(_ i: Int, _ shift: CGVector) -> CIImage {
            let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
            let keys = ["inputRVector", "inputGVector", "inputBVector"]
            var parameters: [String: Any] = ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)]
            for (n, key) in keys.enumerated() {
                parameters[key] = n == i ? CIVector(x: n == 0 ? 1 : 0, y: n == 1 ? 1 : 0, z: n == 2 ? 1 : 0, w: 0) : zero
            }
            return image.clampedToExtent().applyingFilter("CIColorMatrix", parameters: parameters)
                .transformed(by: CGAffineTransform(translationX: shift.dx, y: shift.dy)).cropped(to: e)
        }
        let rg = channel(0, red).applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: channel(1, .zero)])
        return channel(2, blue).applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: rg])
    }

    private static func vhs(_ image: CIImage, amount: Double, density: Double, time: Time) -> CIImage {
        let e = image.extent, h = e.height
        var out = splitChannels(
            image, red: CGVector(dx: (0.002 + 0.008 * amount) * h, dy: 0), blue: CGVector(dx: -(0.002 + 0.006 * amount) * h, dy: 0))
        out = out.clampedToExtent().applyingGaussianBlur(sigma: (0.0008 + 0.002 * amount) * h).cropped(to: e)
        let lines = CIFilter.stripesGenerator()
        lines.center = CGPoint(x: e.minX, y: e.minY)
        lines.width = Float(max(1, (0.002 + 0.006 * density) * h))
        lines.sharpness = 1
        lines.color0 = CIColor(red: 1, green: 1, blue: 1)
        let dim = 1 - 0.35 * amount
        lines.color1 = CIColor(red: dim, green: dim, blue: dim)
        if let stripes = lines.outputImage?.cropped(to: e) {
            out = stripes.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: out])
        }
        return grain(out, amount: 0.25 * amount, time: time)
    }

    /// `option`: horizontal (left side mirrored onto the right), vertical (top onto the
    /// bottom) or quad. `seam` is where the fold sits, 0…1 across (or down) the frame.
    private static func mirror(_ image: CIImage, option: String, seam: Double) -> CIImage {
        let e = image.extent
        func fold(_ image: CIImage, horizontal: Bool) -> CIImage {
            if horizontal {
                let x = e.minX + e.width * seam
                let kept = image.cropped(to: CGRect(x: e.minX, y: e.minY, width: x - e.minX, height: e.height))
                let flipped = kept.transformed(
                    by: CGAffineTransform(translationX: -x, y: 0).concatenating(CGAffineTransform(scaleX: -1, y: 1))
                        .concatenating(CGAffineTransform(translationX: x, y: 0)))
                return kept.composited(over: flipped.composited(over: image)).cropped(to: e)
            }
            let y = e.maxY - e.height * seam
            let kept = image.cropped(to: CGRect(x: e.minX, y: y, width: e.width, height: e.maxY - y))
            let flipped = kept.transformed(
                by: CGAffineTransform(translationX: 0, y: -y).concatenating(CGAffineTransform(scaleX: 1, y: -1))
                    .concatenating(CGAffineTransform(translationX: 0, y: y)))
            return kept.composited(over: flipped.composited(over: image)).cropped(to: e)
        }
        switch option {
        case "vertical": return fold(image, horizontal: false)
        case "quad": return fold(fold(image, horizontal: true), horizontal: false)
        default: return fold(image, horizontal: true)
        }
    }
}
