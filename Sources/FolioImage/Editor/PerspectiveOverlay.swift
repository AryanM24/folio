import CoreGraphics
import FolioKit
import SwiftUI
import Vision

/// Perspective correction for the whole document (`EditRecipe.perspective`): drag four
/// corners on the original, or let Vision find a rectangle (a page, a sign, a screen).
/// The corrected picture then replaces the original as the space every layer, selection
/// and crop works in.
extension ImageEditorModel {
    /// Start moving the corners, from the current correction or the picture's corners.
    func beginPerspective() {
        perspectiveDraft = recipe.perspective ?? Quad.unit
    }

    func applyPerspective() {
        guard let draft = perspectiveDraft else { return }
        perspectiveDraft = nil
        setPerspective(draft == Quad.unit ? nil : draft, "Perspective")
    }

    /// One undo step that changes the correction and keeps the layers on their content.
    func setPerspective(_ quad: Quad?, _ actionName: String) {
        let original = document.source.pixelSize, assets = document.assets
        commit(actionName) { $0.setPerspective(quad, originalSize: original, assets: assets) }
    }

    func cancelPerspective() { perspectiveDraft = nil }

    func removePerspective() {
        perspectiveDraft = nil
        setPerspective(nil, "Remove Perspective")
    }

    /// Find the most prominent rectangle in the original and use its corners.
    func autoPerspective() {
        let proxy = document.source.proxy
        runBusy("Looking for edges…") {
            let quad = try? await offCooperativePool { try Self.detectQuad(in: proxy) }
            guard let quad else { return self.showToast("No straight edges found") }
            if self.perspectiveDraft != nil {
                self.perspectiveDraft = quad
            } else {
                self.setPerspective(quad, "Auto Perspective")
            }
        }
    }

    /// The largest rectangle Vision sees, in unit coordinates with a top-left origin.
    /// Blocking: run it off the cooperative pool.
    nonisolated static func detectQuad(in image: CGImage) throws -> Quad? {
        let rectangles = VNDetectRectanglesRequest()
        rectangles.maximumObservations = 1
        rectangles.minimumSize = 0.2
        rectangles.minimumAspectRatio = 0.1
        rectangles.quadratureTolerance = 40
        let document = VNDetectDocumentSegmentationRequest()
        try VNImageRequestHandler(cgImage: image).perform([rectangles, document])
        guard let found = rectangles.results?.first ?? document.results?.first else { return nil }
        // Vision's origin is bottom-left.
        func flip(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: 1 - p.y) }
        return Quad(
            topLeft: flip(found.topLeft), topRight: flip(found.topRight), bottomRight: flip(found.bottomRight),
            bottomLeft: flip(found.bottomLeft))
    }
}

nonisolated extension Quad {
    /// The whole picture, in unit coordinates.
    static let unit = Quad(topLeft: .zero, topRight: CGPoint(x: 1, y: 0), bottomRight: CGPoint(x: 1, y: 1), bottomLeft: CGPoint(x: 0, y: 1))

    var corners: [CGPoint] {
        get { [topLeft, topRight, bottomRight, bottomLeft] }
        set { (topLeft, topRight, bottomRight, bottomLeft) = (newValue[0], newValue[1], newValue[2], newValue[3]) }
    }
}

/// Four draggable corners over the original while `perspectiveDraft` is set. The area
/// outside the quad is dimmed; a grid inside shows where straight lines will end up.
struct PerspectiveOverlay: View {
    let model: ImageEditorModel
    let size: CGSize
    @State private var start: Quad?

    var body: some View {
        if let draft = model.perspectiveDraft {
            let points = draft.corners.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
            ZStack(alignment: .topLeading) {
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: size))
                    p.addLines(points)
                    p.closeSubpath()
                }
                .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                grid(points).stroke(Color.white.opacity(0.5), lineWidth: 0.5)
                Path { p in
                    p.addLines(points)
                    p.closeSubpath()
                }
                .stroke(.white, lineWidth: 1.5)
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(.white)
                        .overlay(Circle().strokeBorder(Hero.accent, lineWidth: 2))
                        .frame(width: 14, height: 14)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                        .position(points[index])
                        .gesture(drag(index))
                        .accessibilityLabel(["Top left", "Top right", "Bottom right", "Bottom left"][index] + " corner")
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }

    /// Lines joining matching points on opposite edges, thirds apart.
    private func grid(_ q: [CGPoint]) -> Path {
        func lerp(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
        return Path { p in
            for t in [1.0 / 3, 2.0 / 3] {
                p.move(to: lerp(q[0], q[1], t)); p.addLine(to: lerp(q[3], q[2], t))
                p.move(to: lerp(q[0], q[3], t)); p.addLine(to: lerp(q[1], q[2], t))
            }
        }
    }

    private func drag(_ index: Int) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard let base = start ?? model.perspectiveDraft else { return }
                start = base
                var quad = base
                let p = base.corners[index]
                quad.corners[index] = CGPoint(
                    x: min(1, max(0, p.x + value.translation.width / max(1, size.width))),
                    y: min(1, max(0, p.y + value.translation.height / max(1, size.height))))
                model.perspectiveDraft = quad
            }
            .onEnded { _ in start = nil }
    }
}

/// The Perspective section of the crop panel.
struct PerspectiveControls: View {
    let model: ImageEditorModel

    var body: some View {
        InspectorSection("Perspective") {
            if model.perspectiveDraft != nil {
                Text("Drag the corners onto something that should be rectangular.")
                    .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button("Cancel") { model.cancelPerspective() }
                        .buttonStyle(.hero(.tertiary, size: .sm, fullWidth: true))
                    Button("Apply") { model.applyPerspective() }
                        .buttonStyle(.hero(.primary, size: .sm, fullWidth: true))
                }
            } else {
                HStack(spacing: 6) {
                    Button("Adjust corners") { model.beginPerspective() }
                        .buttonStyle(.hero(.tertiary, size: .sm, fullWidth: true))
                    Button("Auto") { model.autoPerspective() }
                        .buttonStyle(.hero(.tertiary, size: .sm, fullWidth: true))
                        .help("Find a page, sign or screen and square it up")
                }
                if model.recipe.perspective != nil {
                    Button("Remove perspective") { model.removePerspective() }
                        .buttonStyle(.hero(.ghost, size: .sm))
                }
            }
        }
    }
}
