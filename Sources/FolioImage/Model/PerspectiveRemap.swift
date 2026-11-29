import CoreGraphics

/// A projective map of the plane (3 × 3, row-major, last entry 1).
nonisolated struct Homography: Equatable, Sendable {
    var m: [Double]

    /// Takes the unit square's corners (top-left (0, 0), top-right (1, 0), bottom-right
    /// (1, 1), bottom-left (0, 1)) to `quad`'s. Heckbert's square-to-quad construction.
    init(unitSquareTo q: Quad) {
        let (x0, y0, x1, y1) = (q.topLeft.x, q.topLeft.y, q.topRight.x, q.topRight.y)
        let (x2, y2, x3, y3) = (q.bottomRight.x, q.bottomRight.y, q.bottomLeft.x, q.bottomLeft.y)
        let sx = x0 - x1 + x2 - x3, sy = y0 - y1 + y2 - y3
        let dx1 = x1 - x2, dx2 = x3 - x2, dy1 = y1 - y2, dy2 = y3 - y2
        let den = dx1 * dy2 - dx2 * dy1
        let (g, h) =
            abs(sx) < 1e-12 && abs(sy) < 1e-12 || abs(den) < 1e-12 ? (0, 0) : ((sx * dy2 - dx2 * sy) / den, (dx1 * sy - sx * dy1) / den)
        m = [x1 - x0 + g * x1, x3 - x0 + h * x3, x0, y1 - y0 + g * y1, y3 - y0 + h * y3, y0, g, h, 1]
    }

    private init(_ m: [Double]) { self.m = m }

    func apply(_ p: CGPoint) -> CGPoint {
        let w = m[6] * p.x + m[7] * p.y + m[8]
        guard abs(w) > 1e-12 else { return p }
        return CGPoint(x: (m[0] * p.x + m[1] * p.y + m[2]) / w, y: (m[3] * p.x + m[4] * p.y + m[5]) / w)
    }

    /// The inverse map (the adjugate; the scale doesn't matter for a homography).
    var inverted: Homography {
        let (a, b, c, d, e, f, g, h, i) = (m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8])
        return Homography([
            e * i - f * h, c * h - b * i, b * f - c * e,
            f * g - d * i, a * i - c * g, c * d - a * f,
            d * h - e * g, b * g - a * h, a * e - b * d,
        ])
    }
}

nonisolated extension EditRecipe {
    /// Change the perspective correction and carry every layer with bounds along, so it
    /// stays on the same content: its corners go through old view → original → new view
    /// and become the layer's perspective quad. `originalSize` is the uncorrected source.
    ///
    /// shortcut: retouch strokes, layer masks and fills keep their pixel positions; map them
    /// too if people correct perspective after retouching.
    mutating func setPerspective(_ quad: Quad?, originalSize: CGSize, assets: any AssetStore) {
        let previous = perspective
        let old = previous ?? .unit, new = quad ?? .unit
        perspective = quad
        guard old != new, !layers.isEmpty else { return }
        func size(_ q: Quad?) -> CGSize { q.map { SourceImage.correctedSize(originalSize, $0) } ?? originalSize }
        let (from, to) = (size(previous), size(quad))
        let toOriginal = Homography(unitSquareTo: old), fromOriginal = Homography(unitSquareTo: new).inverted
        let map = { (p: CGPoint) -> CGPoint in
            let unit = fromOriginal.apply(toOriginal.apply(CGPoint(x: p.x / from.width, y: p.y / from.height)))
            return CGPoint(x: unit.x * to.width, y: unit.y * to.height)
        }
        layers = layers.remapped(map, parent: .identity, assets: assets)
    }
}

nonisolated extension [Layer] {
    fileprivate func remapped(_ map: (CGPoint) -> CGPoint, parent: CGAffineTransform, assets: any AssetStore) -> [Layer] {
        self.map { layer in
            var layer = layer
            // Children render with their group's transform; a quad is in source pixels either way.
            let chain = layer.transform.concatenating(parent)
            if case .group(var group) = layer.content {
                group.layers = group.layers.remapped(map, parent: chain, assets: assets)
                layer.content = .group(group)
                return layer
            }
            let local = LayerCompositor.contentBounds(layer.content, assets: assets)
            guard !local.isNull else { return layer }
            let box = [
                CGPoint(x: local.minX, y: local.minY), CGPoint(x: local.maxX, y: local.minY), CGPoint(x: local.maxX, y: local.maxY),
                CGPoint(x: local.minX, y: local.maxY),
            ]
            var quad = Quad.unit
            quad.corners = (layer.perspective?.corners ?? box.map { $0.applying(chain) }).map(map)
            layer.perspective = quad
            return layer
        }
    }
}
