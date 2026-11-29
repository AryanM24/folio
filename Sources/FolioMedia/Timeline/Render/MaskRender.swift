import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Turns a clip's masks into one matte: opaque grey, white where the picture (or the effect)
/// shows, black where it doesn't. Shapes are drawn per frame from their keyframes; people
/// and subjects come from the cached segmentation movies.
nonisolated enum MaskRender {
    /// The union of `masks` over `extent`. Segmentation masks that aren't ready yet count as
    /// "everything", so unprocessed frames show the whole picture.
    static func matte(_ masks: [ClipMask], in extent: CGRect, _ context: EffectGraph.Context) -> CIImage {
        let black = CIImage(color: CIColor.black).cropped(to: extent)
        return masks.filter(\.isEnabled).reduce(nil as CIImage?) { union, mask in
            let m = matte(mask, in: extent, context)
            return union.map { m.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? m
        } ?? black
    }

    static func matte(_ mask: ClipMask, in extent: CGRect, _ context: EffectGraph.Context) -> CIImage {
        var m = shape(mask, in: extent, context)
        let feather = mask.feather.value(at: context.offset)
        if feather > 0 { m = m.clampedToExtent().applyingGaussianBlur(sigma: feather * extent.height).cropped(to: extent) }
        if mask.invert { m = m.applyingFilter("CIColorInvert") }
        let opacity = min(1, max(0, mask.opacity.value(at: context.offset)))
        if opacity < 1 {
            m = m.applyingFilter(
                "CIColorMatrix",
                parameters: [
                    "inputRVector": CIVector(x: opacity, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: opacity, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: opacity, w: 0),
                ])
        }
        return m
    }

    /// The mask's rectangle in Core Image's y-up pixels.
    static func pixels(_ r: Rect, in e: CGRect) -> CGRect {
        CGRect(
            x: e.minX + r.x * e.width, y: e.minY + (1 - r.y - r.height) * e.height, width: r.width * e.width, height: r.height * e.height)
    }

    private static func shape(_ mask: ClipMask, in e: CGRect, _ context: EffectGraph.Context) -> CIImage {
        let black = CIImage(color: CIColor.black).cropped(to: e)
        let white = CIImage(color: CIColor.white)
        if let subject = mask.segmentationSubject {
            guard let source = context.source, let time = context.sourceTime,
                let found = context.scene.masks[RenderScene.maskKey(source.id, subject)]?.mask(at: time)
            else { return white.cropped(to: e) }
            let m = found.extent
            return found.transformed(
                by: CGAffineTransform(translationX: -m.minX, y: -m.minY)
                    .concatenating(CGAffineTransform(scaleX: e.width / m.width, y: e.height / m.height))
                    .concatenating(CGAffineTransform(translationX: e.minX, y: e.minY))
            ).applyingFilter(
                "CIColorMatrix",
                parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)]
            )
            .cropped(to: e)
        }
        let box = pixels(mask.rect.value(at: context.offset), in: e)
        guard box.width >= 1, box.height >= 1 else { return black }
        switch mask.kind {
        case .rectangle, .person, .subject:
            return white.cropped(to: box.intersection(e)).composited(over: black)
        case .roundedRect:
            let g = CIFilter.roundedRectangleGenerator()
            g.extent = box
            g.radius = Float(mask.cornerRadius * min(box.width, box.height))
            g.color = .white
            return (g.outputImage ?? white.cropped(to: box)).cropped(to: e).composited(over: black)
        case .ellipse:
            // A unit circle with a soft rim one pixel wide at most, stretched over the box.
            let g = CIFilter.radialGradient()
            g.center = .zero
            g.radius0 = 99
            g.radius1 = 100
            g.color0 = .white
            g.color1 = .black
            let circle = g.outputImage?.cropped(to: CGRect(x: -100, y: -100, width: 200, height: 200))
            return circle?.transformed(by: CGAffineTransform(scaleX: box.width / 200, y: box.height / 200))
                .transformed(by: CGAffineTransform(translationX: box.midX, y: box.midY)).cropped(to: e).composited(over: black) ?? black
        case .polygon: return polygon(mask, box: box, in: e) ?? black
        }
    }

    /// Drawn at up to 384 px tall (the feather and the upscale soften it) and stretched back.
    private static func polygon(_ mask: ClipMask, box: CGRect, in e: CGRect) -> CIImage? {
        let pts = mask.points.filter { $0.x.isFinite && $0.y.isFinite }
        guard pts.count >= 3 else { return nil }
        let scale = min(1, 384 / max(1, e.height))
        let w = max(2, Int((e.width * scale).rounded())), h = max(2, Int((e.height * scale).rounded()))
        guard
            let context = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Points are y down inside the box; the bitmap is y up.
        let mapped = pts.map {
            CGPoint(x: (box.minX - e.minX + $0.x * box.width) * scale, y: (box.minY - e.minY + (1 - $0.y) * box.height) * scale)
        }
        context.setFillColor(gray: 1, alpha: 1)
        context.addPath(path(mapped, smooth: mask.smooth))
        context.fillPath()
        guard let image = context.makeImage() else { return nil }
        return CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
            .transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY)).cropped(to: e)
    }

    /// Straight edges, or a closed Catmull-Rom spline through the points (as cubic Béziers).
    static func path(_ p: [CGPoint], smooth: Bool) -> CGPath {
        let path = CGMutablePath()
        guard let first = p.first else { return path }
        path.move(to: first)
        if smooth, p.count >= 3 {
            let n = p.count
            for i in 0..<n {
                let p0 = p[(i + n - 1) % n], p1 = p[i], p2 = p[(i + 1) % n], p3 = p[(i + 2) % n]
                path.addCurve(
                    to: p2, control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                    control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
            }
        } else {
            for point in p.dropFirst() { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}
