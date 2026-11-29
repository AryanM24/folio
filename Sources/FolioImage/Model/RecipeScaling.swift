import CoreGraphics

// Scaling a recipe's source-pixel coordinates, so an SVG can be drawn again at another
// size and keep its edits. Unit-space fields (crop, perspective) and layer-space content
// need nothing: scaling top-level layer transforms carries every child along.

nonisolated extension EditRecipe {
    /// The same edits for a source `k` times as large.
    func scaled(by k: Double) -> EditRecipe {
        guard k > 0, k != 1 else { return self }
        var r = self
        r.layers = layers.map { $0.scaled(by: k, topLevel: true) }
        r.guides = guides.map {
            var g = $0; g.position *= k; return g
        }
        r.canvasMargins = canvasMargins.map {
            CanvasMargins(top: $0.top * k, left: $0.left * k, bottom: $0.bottom * k, right: $0.right * k)
        }
        return r
    }
}

nonisolated extension Layer {
    fileprivate func scaled(by k: Double, topLevel: Bool) -> Layer {
        var l = self
        if topLevel { l.transform = transform.concatenating(CGAffineTransform(scaleX: k, y: k)) }
        if var quad = perspective {
            quad.corners = quad.corners.map { $0.scaled(k) }
            l.perspective = quad
        }
        if var mask {
            mask.feather *= k
            if case .selection(let spec) = mask.source { mask.source = .selection(spec.scaled(by: k)) }
            l.mask = mask
        }
        l.effects = effects.map { effect in
            switch effect {
            case .dropShadow(var s):
                s.distance *= k
                s.blur *= k
                return .dropShadow(s)
            case .stroke(var s):
                s.width *= k
                return .stroke(s)
            case .outerGlow(var g):
                g.radius *= k
                return .outerGlow(g)
            }
        }
        switch content {
        case .group(var group):
            group.layers = group.layers.map { $0.scaled(by: k, topLevel: false) }
            l.content = .group(group)
        case .retouch(let strokes):
            l.content = .retouch(strokes.map { $0.scaled(by: k) })
        case .adjustment(.blur(let radius)): l.content = .adjustment(.blur(radius: radius * k))
        case .adjustment(.pixelate(let size)): l.content = .adjustment(.pixelate(size: size * k))
        default: break
        }
        return l
    }
}

nonisolated extension RetouchStroke {
    fileprivate func scaled(by k: Double) -> RetouchStroke {
        var s = self
        switch area {
        case .brush(let points, let radius): s.area = .brush(points: points.map { $0.scaled(k) }, radius: radius * k)
        case .rect(let rect): s.area = .rect(rect.scaled(k))
        case .selection(let spec): s.area = .selection(spec.scaled(by: k))
        }
        s.sourceOffset = sourceOffset.map { CGSize(width: $0.width * k, height: $0.height * k) }
        s.patch = patch.map { PlacedAsset(asset: $0.asset, rect: $0.rect.scaled(k)) }
        if tool == .blur || tool == .pixelate { s.amount *= k }
        return s
    }
}

nonisolated extension SelectionSpec {
    func scaled(by k: Double) -> SelectionSpec {
        var s = self
        s.ops = ops.map { op in
            var op = op
            switch op.shape {
            case .rect(let r): op.shape = .rect(r.scaled(k))
            case .ellipse(let r): op.shape = .ellipse(r.scaled(k))
            case .polygon(let points): op.shape = .polygon(points.map { $0.scaled(k) })
            case .path(let path): op.shape = .path(path.applying(CGAffineTransform(scaleX: k, y: k)))
            case .wand(let seed, let tolerance, let contiguous, let all):
                op.shape = .wand(seed: seed.scaled(k), tolerance: tolerance, contiguous: contiguous, sampleAllLayers: all)
            default: break
            }
            return op
        }
        s.feather *= k
        s.expand *= k
        s.smooth *= k
        s.refineEdge *= k
        return s
    }
}

nonisolated extension VectorPath {
    func applying(_ t: CGAffineTransform) -> VectorPath {
        VectorPath(
            elements: elements.map { e in
                switch e {
                case .move(let p): .move(to: p.applying(t))
                case .line(let p): .line(to: p.applying(t))
                case .quad(let p, let c): .quad(to: p.applying(t), control: c.applying(t))
                case .curve(let p, let c1, let c2): .curve(to: p.applying(t), control1: c1.applying(t), control2: c2.applying(t))
                case .close: .close
                }
            })
    }
}

nonisolated extension CGPoint {
    fileprivate func scaled(_ k: Double) -> CGPoint { CGPoint(x: x * k, y: y * k) }
}

nonisolated extension CGRect {
    fileprivate func scaled(_ k: Double) -> CGRect { CGRect(x: minX * k, y: minY * k, width: width * k, height: height * k) }
}
