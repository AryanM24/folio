import CoreGraphics
import CoreText
import Foundation

// 0.2 markup becomes shape and text layers, so one set of tools (Text, Shape, Brush and
// the Layers panel) edits everything. Both live in source pixels, so a markup item maps
// to a layer with an identity transform and looks the same, except that layers sit under
// the vignette while markup was drawn over it.

nonisolated extension EditRecipe {
    /// Move `markup` onto the top of the layer stack, in drawing order.
    mutating func migrateMarkup() {
        guard !markup.isEmpty else { return }
        layers += markup.map(Layer.init(markup:))
        markup = []
    }
}

nonisolated extension Layer {
    init(markup item: MarkupItem) {
        let stroke = StrokeSpec(color: item.color, width: item.lineWidth)
        switch item.kind {
        case .text:
            let font = CTFontCreateUIFontForLanguage(.system, item.fontSize, nil)
            let name = font.map { CTFontCopyPostScriptName($0) as String } ?? "Helvetica"
            self.init(
                name: item.text.isEmpty ? "Text" : String(item.text.prefix(30)),
                content: .text(
                    TextSpec(
                        runs: [TextRun(text: item.text, fontName: name, size: item.fontSize, color: item.color)], lineHeight: 1.2)))
            let origin = item.points.first ?? .zero
            transform = CGAffineTransform(translationX: origin.x, y: origin.y)
        case .rectangle:
            self.init(name: "Rectangle", content: .shape(ShapeSpec(geometry: .rectangle(item.rect, cornerRadius: 0), stroke: stroke)))
        case .ellipse:
            self.init(name: "Ellipse", content: .shape(ShapeSpec(geometry: .ellipse(item.rect), stroke: stroke)))
        case .arrow:
            let tail = item.points.first ?? .zero, head = item.points.last ?? .zero
            self.init(
                name: "Arrow",
                content: .shape(
                    ShapeSpec(
                        geometry: .line(from: tail, to: head, startHead: .none, endHead: .closed), stroke: stroke)))
        case .pen, .highlighter:
            let highlighter = item.kind == .highlighter
            let geometry: ShapeSpec.Geometry
            var spec: ShapeSpec
            if item.points.count == 1, let p = item.points.first {
                let r = item.lineWidth / 2
                geometry = .ellipse(CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                spec = ShapeSpec(geometry: geometry, fill: .solid(item.color))
            } else {
                let elements = item.points.enumerated().map {
                    $0.offset == 0 ? VectorPath.Element.move(to: $0.element) : .line(to: $0.element)
                }
                var line = stroke
                if highlighter { line.cap = .butt }
                spec = ShapeSpec(geometry: .path(VectorPath(elements: elements)), stroke: line)
            }
            self.init(name: highlighter ? "Highlighter" : "Pen", content: .shape(spec))
            if highlighter {
                // Translucent and multiplied, as the markup highlighter drew it.
                opacity = 0.4
                blend = .multiply
            }
        }
    }
}
