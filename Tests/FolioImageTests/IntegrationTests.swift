import CoreGraphics
import CoreImage
import Testing

@testable import FolioImage

/// Phase 2 integration: markup as layers, paint in layer space, perspective, canvas size,
/// nested layer moves, transform fields, export profiles, lazy animation frames.
@Suite struct MarkupMigrationTests {
    @Test func everyKindBecomesALayer() {
        var recipe = EditRecipe()
        let red = RGBA(red: 1, green: 0, blue: 0)
        recipe.markup = MarkupItem.Kind.allCases.map { kind in
            MarkupItem(kind: kind, points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 40)], color: red, lineWidth: 6, text: "Hi")
        }
        recipe.migrateMarkup()
        #expect(recipe.markup.isEmpty)
        #expect(recipe.layers.map(\.name) == ["Pen", "Highlighter", "Arrow", "Rectangle", "Ellipse", "Hi"])
        #expect(recipe.layers[1].blend == .multiply && recipe.layers[1].opacity == 0.4)
        guard case .text(let text) = recipe.layers[5].content else {
            Issue.record("not text")
            return
        }
        #expect(text.string == "Hi" && recipe.layers[5].transform.tx == 10)
    }

    @Test func migratedMarkupRendersWhereMarkupDid() throws {
        let source = try SourceImage(data: TestImages.data(.png, width: 120, height: 80))
        var recipe = EditRecipe()
        recipe.markup = [MarkupItem(kind: .pen, points: [CGPoint(x: 20, y: 40), CGPoint(x: 100, y: 40)], color: RGBA(red: 0, green: 1, blue: 0), lineWidth: 10)]
        let before = try RenderPipeline.render(source, recipe: recipe, final: true)
        recipe.migrateMarkup()
        let after = try RenderPipeline.render(source, recipe: recipe, final: true)
        let a = TestImages.pixel(before, x: 60, y: 40), b = TestImages.pixel(after, x: 60, y: 40)
        #expect(b.g > 200 && b.r < 60 && abs(a.g - b.g) < 8)
    }
}

@MainActor @Suite struct PaintLayerTests {
    @Test func strokesLandInTheLayersOwnSpace() {
        let model = ImageEditorModel(document: ImageDocument())
        model.undoManager = UndoManager()
        model.addPaintLayer()
        let id = model.layerState.selectedID!
        model.transformLayer(id, by: CGAffineTransform(scaleX: 2, y: 2).concatenating(CGAffineTransform(translationX: 100, y: 0)))
        model.addBrushStroke(BrushStroke(points: [.init(location: CGPoint(x: 300, y: 200))], size: 20))
        guard case .paint(let paint) = model.recipe.layers[0].content else {
            Issue.record("not paint")
            return
        }
        #expect(paint.strokes[0].points[0].location == CGPoint(x: 100, y: 100))
        #expect(paint.strokes[0].size == 10)
    }
}
