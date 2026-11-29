import AppKit
import CoreGraphics
import CoreImage
import Testing

@testable import FolioImage

@Suite struct ExportProfileTests {
    @Test func exportConvertsToTheChosenProfile() throws {
        let source = try SourceImage(data: TestImages.data(.png))
        var options = ExportOptions(format: .png)
        let kept = TestImages.decode(try ImageSaver.export(source, recipe: EditRecipe(), assets: InMemoryAssetStore(), options: options))
        #expect((kept.colorSpace?.name as String?)?.contains("SRGB") == true)
        options.profile = .displayP3
        let p3 = TestImages.decode(try ImageSaver.export(source, recipe: EditRecipe(), assets: InMemoryAssetStore(), options: options))
        #expect((p3.colorSpace?.name as String?)?.contains("P3") == true)
        // Pure sRGB red lies inside P3, so its stored red value drops when converted.
        func storedRed(_ image: CGImage) -> UInt8 { CFDataGetBytePtr(image.dataProvider!.data)![299 * image.bytesPerRow] }
        #expect(storedRed(p3) < storedRed(kept) - 5)
    }

    @Test func animatedExportsUseTheChosenProfileToo() throws {
        let frames = [0.0, 1.0].map { _ in AnimatedImage.Frame(image: TestImages.cgImage(width: 40, height: 30), delay: 0.25) }
        let source = try SourceImage(data: AnimatedImage(frames: frames, loopCount: 0).encoded(as: .png))
        #expect(source.frameCount == 2)
        var options = ExportOptions(format: .png)
        options.profile = .displayP3
        let out = try AnimatedImage(data: ImageSaver.export(source, recipe: EditRecipe(), assets: InMemoryAssetStore(), options: options))
        let decoded = try out.frames.map { try $0.decoded() }
        #expect(decoded.count == 2)
        #expect(decoded.allSatisfy { ($0.colorSpace?.name as String?)?.contains("P3") == true })
    }
}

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
        recipe.markup = [
            MarkupItem(
                kind: .pen, points: [CGPoint(x: 20, y: 40), CGPoint(x: 100, y: 40)], color: RGBA(red: 0, green: 1, blue: 0), lineWidth: 10)
        ]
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

    @Test func eraserCutsPixelLayersWithoutChangingTheAsset() throws {
        let model = ImageEditorModel(document: ImageDocument())
        model.undoManager = UndoManager()
        try model.addImageLayer(TestImages.data(.png, width: 40, height: 40))
        let before = model.recipe.layers[0]
        let toSource = try #require(model.recipe.layers.transformChain(to: before.id))
        let fit = hypot(toSource.a, toSource.b)
        model.addBrushStroke(
            BrushStroke(points: [.init(location: CGPoint(x: 20, y: 20).applying(toSource))], size: 8 * fit, hardness: 1, isEraser: true))
        var after = model.recipe.layers[0]
        #expect(after.content == before.content, "the asset is untouched")
        let marks = try #require(after.erasure)
        #expect(marks.strokes.count == 1 && !marks.strokes[0].isEraser)
        after.transform = .identity
        let extent = CGRect(x: 0, y: 0, width: 40, height: 40)
        let image = LayerCompositor.composite(
            base: CIImage(color: .clear).cropped(to: extent), layers: [after], assets: model.document.assets, scale: 1)
        let cg = try RenderPipeline.rasterize(image, extent: extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        #expect(TestImages.pixel(cg, x: 20, y: 20).a == 0, "erased")
        #expect(TestImages.pixel(cg, x: 2, y: 2).a == 255, "kept")
    }
}

@MainActor @Suite struct NestedLayerTests {
    let model: ImageEditorModel

    init() {
        model = ImageEditorModel(document: ImageDocument())
        model.undoManager = UndoManager()
        for name in ["A", "B", "C"] { model.addTextLayer(name) }
        // Group C, then move the group.
        model.groupSelectedLayer()
        model.transformLayer(model.layerState.selectedID!, by: CGAffineTransform(translationX: 100, y: 0))
    }

    @Test func thumbnailsUseTheGroupsTransform() throws {
        let group = model.recipe.layers[2]
        guard case .group(let spec) = group.content else {
            Issue.record("not a group")
            return
        }
        let child = try #require(spec.layers.first)
        let plain = LayersPanel.thumbnailLayer(child, in: model.recipe.layers)
        #expect(plain.transform == child.transform.concatenating(group.transform))
        #expect(plain.transform.tx == child.transform.tx + 100)
    }

    @Test func rowsNestAndCollapse() {
        let layers = model.recipe.layers
        let group = layers[2]
        #expect(LayersPanel.rows(layers, collapsed: []).map(\.layer.name) == ["Group", "C", "B", "A"])
        #expect(LayersPanel.rows(layers, collapsed: []).map(\.depth) == [0, 1, 0, 0])
        #expect(LayersPanel.rows(layers, collapsed: [group.id]).map(\.layer.name) == ["Group", "B", "A"])
    }

    @Test func movingIntoAGroupKeepsThePlaceOnCanvas() throws {
        let a = model.recipe.layers[0]
        let before = model.recipe.layers.transformChain(to: a.id)!
        let rows = LayersPanel.rows(model.recipe.layers, collapsed: [])
        // Drag A (last row) to just above C (row 1): into the group.
        let move = try #require(LayersPanel.move(from: [3], to: 1, rows: rows))
        model.moveLayer(move.id, above: move.anchor)
        guard case .group(let group) = model.recipe.layers[1].content else {
            Issue.record("group moved")
            return
        }
        #expect(model.recipe.layers.map(\.name) == ["B", "Group"])
        #expect(group.layers.map(\.name) == ["C", "A"])
        #expect(model.recipe.layers.transformChain(to: a.id) == before)
        // A group can't go inside itself; to the bottom works.
        model.moveLayer(model.recipe.layers[1].id, above: a.id)
        #expect(model.recipe.layers.map(\.name) == ["B", "Group"])
        model.moveLayer(model.recipe.layers[1].id, above: nil)
        #expect(model.recipe.layers.map(\.name) == ["Group", "B"])
    }
}

@MainActor @Suite struct TransformFieldTests {
    @Test func typedValuesMoveScaleAndRotateAboutTheCenter() {
        let model = ImageEditorModel(document: ImageDocument())
        model.undoManager = UndoManager()
        model.addShapeLayer(.rectangle(CGRect(x: 100, y: 100, width: 200, height: 100), cornerRadius: 0))
        let id = model.layerState.selectedID!
        func box() -> CGRect { LayerCompositor.bounds(of: model.selectedLayer!, assets: model.document.assets) }
        let start = box()
        model.setLayerPosition(id, x: 400)
        #expect(abs(box().minX - 400) < 0.5 && abs(box().minY - start.minY) < 0.5)
        let center = CGPoint(x: box().midX, y: box().midY)
        model.setLayerRotation(id, degrees: 90)
        #expect(abs(box().width - start.height) < 1 && abs(box().midX - center.x) < 0.5 && abs(box().midY - center.y) < 0.5)
        model.setLayerScale(id, percent: 50)
        let t = model.selectedLayer!.transform
        #expect(abs(hypot(t.a, t.b) - 0.5) < 0.001 && abs(atan2(t.b, t.a) - .pi / 2) < 0.001)
        #expect(abs(box().midX - center.x) < 0.5)
    }
}

@Suite struct DevelopControlTests {
    @Test func rawSlidersCreateAndDropTheSettings() {
        var recipe = EditRecipe()
        #expect(recipe.rawSettings[value: \.contrast, auto: 0.5] == 0.5 && recipe.raw == nil)
        recipe.rawSettings[value: \.contrast, auto: 0.5] = 0.8
        #expect(recipe.raw?.contrast == 0.8)
        recipe.rawSettings.exposure = 1
        recipe.rawSettings[value: \.contrast, auto: 0.5] = 0.5
        #expect(recipe.raw?.contrast == nil && recipe.raw?.exposure == 1, "back at Auto")
        recipe.rawSettings.exposure = 0
        #expect(recipe.raw == nil, "all defaults: no RAW settings, so the file renders as the camera made it")
    }
}

@Suite struct SVGSizeTests {
    @Test func svgKeepsItsDocumentToRedrawAtAnotherSize() throws {
        let svg = Data(
            #"<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100"><rect width="200" height="100" fill="red"/></svg>"#.utf8)
        let first = try SourceImage(data: svg)
        #expect(first.svgData == svg && first.pixelSize == CGSize(width: 2048, height: 1024))
        let again = try SourceImage(data: first.svgData!, svgLongEdge: 512)
        #expect(again.pixelSize == CGSize(width: 512, height: 256) && again.type == .svg)
        #expect(try SourceImage(data: TestImages.data(.png)).svgData == nil)
    }

    @Test func editsScaleWithTheSVG() {
        var recipe = EditRecipe()
        var layer = Layer(name: "T", content: .text(TextSpec(runs: [TextRun(text: "Hi")])))
        layer.transform = CGAffineTransform(translationX: 100, y: 50)
        layer.effects = [.dropShadow(ShadowEffect(distance: 10))]
        let stroke = RetouchStroke(tool: .blur, area: .brush(points: [CGPoint(x: 10, y: 20)], radius: 8), amount: 4)
        recipe.layers = [layer, Layer(name: "R", content: .retouch([stroke]))]
        recipe.guides = [Guide(axis: .vertical, position: 300)]
        recipe.crop = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        let half = recipe.scaled(by: 0.5)
        #expect(half.layers[0].transform == CGAffineTransform(a: 0.5, b: 0, c: 0, d: 0.5, tx: 50, ty: 25))
        #expect(half.layers[0].effects == [.dropShadow(ShadowEffect(distance: 5, blur: 5))])
        #expect(half.guides[0].position == 150 && half.crop == recipe.crop, "unit crop unchanged")
        guard case .retouch(let strokes) = half.layers[1].content, case .brush(let points, let radius) = strokes[0].area else {
            Issue.record("retouch")
            return
        }
        #expect(points == [CGPoint(x: 5, y: 10)] && radius == 4 && strokes[0].amount == 2)
    }
}

@Suite struct LazyFrameTests {
    @Test func framesDecodeOnDemandAndStreamThroughTheEncoder() throws {
        let frames = [0.0, 1.0].map { _ in AnimatedImage.Frame(image: TestImages.cgImage(width: 40, height: 30), delay: 0.25) }
        let gif = try AnimatedImage(frames: frames, loopCount: 0).encoded(as: .gif)
        let read = try AnimatedImage(data: gif)
        #expect(try read.frames.count == 2 && read.frames[1].decoded().width == 40)
        var seen = 0
        let halved = try read.encoded(as: .gif) { image in
            seen += 1
            return image.cropping(to: CGRect(x: 0, y: 0, width: 20, height: 15))!
        }
        #expect(seen == 2)
        let back = try AnimatedImage(data: halved)
        #expect(back.frames.count == 2 && back.frames[0].image.width == 20 && abs(back.frames[1].delay - 0.25) < 0.01)
    }
}

@MainActor @Suite struct PrintTests {
    @Test func printDocumentReachesTheEditorThroughTheWindow() {
        let model = ImageEditorModel(document: ImageDocument())
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [], backing: .buffered, defer: true)
        let next = window.nextResponder
        let installer = PrintResponderInstaller.InstallerView(model: model)
        window.contentView?.addSubview(installer)
        #expect(window.nextResponder === installer.responder && installer.responder.nextResponder === next)
        #expect(installer.responder.responds(to: NSSelectorFromString("printDocument:")))
        installer.removeFromSuperview()
        window.contentView?.addSubview(installer)
        #expect(installer.responder.nextResponder === next, "installs once")
    }
}

@Suite struct CanvasSizeTests {
    let source = try! SourceImage(data: TestImages.data(.png))

    @Test func growingAddsTransparentSpaceAtTheAnchor() throws {
        var recipe = EditRecipe()
        recipe.applyCanvasSize(width: 600, height: 300, anchor: .zero, sourceSize: source.pixelSize)
        #expect(recipe.canvasMargins == CanvasMargins(right: 200))
        let out = try RenderPipeline.render(source, recipe: recipe, final: true)
        #expect(out.width == 600 && out.height == 300)
        #expect(TestImages.pixel(out, x: 500, y: 150).a == 0)
        #expect(TestImages.pixel(out, x: 10, y: 10).r > 245, "the picture stays at the top left")
        recipe.rotateClockwise()
        #expect(recipe.canvasMargins == CanvasMargins(bottom: 200), "margins turn with the picture")
    }

    @Test func shrinkingCropsAndKeepsResizeScale() throws {
        var recipe = EditRecipe()
        recipe.resize = PixelSize(width: 200, height: 150)
        recipe.applyCanvasSize(width: 200, height: 150, anchor: .zero, sourceSize: source.pixelSize)
        #expect(recipe.canvasMargins == nil)
        #expect(recipe.resize == PixelSize(width: 100, height: 75))
        recipe.resize = nil
        let out = try RenderPipeline.render(source, recipe: recipe, final: true)
        #expect(out.width == 200 && out.height == 150)
        #expect(TestImages.mean(out).b > 245, "the white top-left quarter")
    }

    @Test func straightenedPicturesKeepClearMargins() throws {
        var recipe = EditRecipe()
        recipe.straighten = 10
        recipe.applyCanvasSize(width: 500, height: 300, anchor: CGPoint(x: 1, y: 0.5), sourceSize: source.pixelSize)
        let out = try RenderPipeline.render(source, recipe: recipe, final: true)
        #expect(out.width == 500 && TestImages.pixel(out, x: 20, y: 150).a == 0)
    }
}

@Suite struct PerspectiveTests {
    let source = try! SourceImage(data: TestImages.data(.png))

    @Test func layersFollowTheContentWhenTheCorrectionChanges() {
        let original = CGSize(width: 400, height: 300)
        var recipe = EditRecipe()
        let shape = ShapeSpec(geometry: ShapeKind.rectangle.geometry(from: CGPoint(x: 300, y: 100), to: CGPoint(x: 340, y: 140)))
        recipe.layers = [Layer(name: "Box", content: .shape(shape))]
        let b = LayerCompositor.bounds(of: recipe.layers[0], assets: InMemoryAssetStore())
        // Keep the right half: x 300 of the original lands at x 100 of a 200 px wide view.
        let right = Quad(
            topLeft: CGPoint(x: 0.5, y: 0), topRight: CGPoint(x: 1, y: 0), bottomRight: CGPoint(x: 1, y: 1),
            bottomLeft: CGPoint(x: 0.5, y: 1))
        recipe.setPerspective(right, originalSize: original, assets: InMemoryAssetStore())
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) < 0.5 }
        let moved = recipe.layers[0].perspective?.topLeft ?? .zero
        #expect(near(moved, CGPoint(x: b.minX - 200, y: b.minY)), "\(moved)")
        // A real keystone and back again: the box returns to where it was.
        let tilt = Quad(
            topLeft: CGPoint(x: 0.1, y: 0.05), topRight: CGPoint(x: 0.95, y: 0.1), bottomRight: CGPoint(x: 0.9, y: 0.95),
            bottomLeft: CGPoint(x: 0.05, y: 0.9))
        recipe.setPerspective(tilt, originalSize: original, assets: InMemoryAssetStore())
        recipe.setPerspective(nil, originalSize: original, assets: InMemoryAssetStore())
        let corners = recipe.layers[0].perspective?.corners ?? []
        let box = [
            CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY), CGPoint(x: b.minX, y: b.maxY),
        ]
        #expect(corners.count == 4 && zip(corners, box).allSatisfy(near), "\(corners)")
        #expect(recipe.perspective == nil)
    }

    @Test func quadBecomesTheCanvas() throws {
        var recipe = EditRecipe()
        recipe.perspective = Quad(
            topLeft: .zero, topRight: CGPoint(x: 0.5, y: 0), bottomRight: CGPoint(x: 0.5, y: 0.5), bottomLeft: CGPoint(x: 0, y: 0.5))
        let out = try RenderPipeline.render(source, recipe: recipe, final: true)
        #expect(out.width == 200 && out.height == 150)
        let mean = TestImages.mean(out)
        #expect(mean.r > 245 && mean.g > 245 && mean.b > 245, "only the white quarter is left")
    }

    @Test func correctedViewIsCachedAndIdempotent() {
        let quad = Quad(
            topLeft: CGPoint(x: 0.1, y: 0.1), topRight: CGPoint(x: 0.9, y: 0.2), bottomRight: CGPoint(x: 0.8, y: 0.9),
            bottomLeft: CGPoint(x: 0.2, y: 0.8))
        let view = source.corrected(quad)
        #expect(view !== source && view.pixelSize == SourceImage.correctedSize(source.pixelSize, quad))
        #expect(source.corrected(quad) === view && view.corrected(quad) === view)
        #expect(view.corrected(nil) === source)
        #expect(view.data == source.data, "saving keeps the original bytes and metadata")
    }

    @Test func detectsARectangle() throws {
        // A white card, tilted, on black.
        let ctx = CGContext(
            data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.addLines(between: [CGPoint(x: 80, y: 60), CGPoint(x: 330, y: 40), CGPoint(x: 350, y: 250), CGPoint(x: 60, y: 240)])
        ctx.fillPath()
        guard let quad = try ImageEditorModel.detectQuad(in: ctx.makeImage()!) else {
            Issue.record("no rectangle found")
            return
        }
        // CG is y-up, so the card's top-left in unit, top-left-origin terms is (60/400, 1 − 240/300).
        #expect(abs(quad.topLeft.x - 0.15) < 0.04 && abs(quad.topLeft.y - 0.2) < 0.04)
    }
}
