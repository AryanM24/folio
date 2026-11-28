import FolioKit
import SwiftUI

extension ImageEditorModel {
    /// Image › Canvas Size: make the picture `width` × `height` (cropped pixels, before
    /// resize) with the content pinned at `anchor` (0, 0.5 or 1 on each axis). Growing adds
    /// transparent margins; shrinking crops. Layers keep their place on the content, and a
    /// resize keeps its scale. One undo step.
    func setCanvasSize(width: Int, height: Int, anchor: CGPoint) {
        commit("Canvas Size") { recipe in
            recipe.applyCanvasSize(width: width, height: height, anchor: anchor, sourceSize: source.pixelSize)
        }
    }
}

nonisolated extension EditRecipe {
    mutating func applyCanvasSize(width: Int, height: Int, anchor: CGPoint, sourceSize: CGSize) {
        let g = ImageGeometry(sourceSize: sourceSize, recipe: self)
        let old = g.croppedSize, canvas = g.canvasSize
        var crop = g.cropRect
        var m = g.margins
        // Split each change between the two sides by the anchor; a negative margin eats into the crop.
        func fit(
            _ delta: Double, _ a: Double, _ lead: inout Double, _ trail: inout Double, _ minEdge: inout Double, _ maxEdge: inout Double
        ) {
            let toLead = (delta * a).rounded()
            lead += toLead
            trail += delta - toLead
            if lead < 0 { minEdge -= lead; lead = 0 }
            if trail < 0 { maxEdge += trail; trail = 0 }
        }
        var minX: Double = crop.minX, maxX: Double = crop.maxX, minY: Double = crop.minY, maxY: Double = crop.maxY
        fit(Double(max(1, width)) - old.width, anchor.x, &m.left, &m.right, &minX, &maxX)
        fit(Double(max(1, height)) - old.height, anchor.y, &m.top, &m.bottom, &minY, &maxY)
        maxX = max(minX + 1, maxX)
        maxY = max(minY + 1, maxY)
        crop = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        self.crop = CGRect(
            x: crop.minX / canvas.width, y: crop.minY / canvas.height, width: crop.width / canvas.width, height: crop.height / canvas.height
        )
        canvasMargins = m.isZero ? nil : m
        if let size = resize {
            let new = ImageGeometry(sourceSize: sourceSize, recipe: self).croppedSize
            resize = PixelSize(
                width: Int((Double(size.width) * new.width / old.width).rounded()),
                height: Int((Double(size.height) * new.height / old.height).rounded()))
        }
    }
}

/// Width, height and the anchor the picture stays pinned to.
struct CanvasSizeSheet: View {
    let model: ImageEditorModel
    @State private var width = 0
    @State private var height = 0
    @State private var anchor = CGPoint(x: 0.5, y: 0.5)
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Canvas size").font(.system(size: 13, weight: .semibold)).foregroundStyle(Hero.foreground)
            let current = model.geometry.croppedSize
            Text("Now \(Int(current.width)) × \(Int(current.height)) px. New space is transparent; a smaller canvas crops.")
                .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("Width", value: $width, format: .number).textFieldStyle(.hero).accessibilityLabel("Width in pixels")
                Text("×").foregroundStyle(Hero.muted)
                TextField("Height", value: $height, format: .number).textFieldStyle(.hero).accessibilityLabel("Height in pixels")
                Text("px").font(.system(size: 12)).foregroundStyle(Hero.muted)
            }
            HStack(alignment: .top, spacing: 16) {
                Text("Anchor").font(.system(size: 13)).foregroundStyle(Hero.foreground)
                Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                    ForEach([0.0, 0.5, 1], id: \.self) { y in
                        GridRow {
                            ForEach([0.0, 0.5, 1], id: \.self) { x in
                                let point = CGPoint(x: x, y: y)
                                Button {
                                    anchor = point
                                } label: {
                                    Image(systemName: anchor == point ? "square.fill" : "square")
                                }
                                .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true, isSelected: anchor == point))
                                .accessibilityLabel(Self.anchorName(point))
                                .accessibilityAddTraits(anchor == point ? .isSelected : [])
                            }
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.hero(.tertiary, size: .sm))
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    model.setCanvasSize(width: width, height: height, anchor: anchor)
                    dismiss()
                }
                .buttonStyle(.hero(.primary, size: .sm))
                .keyboardShortcut(.defaultAction)
                .disabled(width < 1 || height < 1 || width > 30_000 || height > 30_000)
            }
        }
        .padding(20)
        .frame(width: 340)
        .background(Hero.overlay)
        .onAppear {
            let size = model.geometry.croppedSize
            width = Int(size.width)
            height = Int(size.height)
        }
    }

    private static func anchorName(_ p: CGPoint) -> String {
        let row = p.y == 0 ? "Top" : p.y == 1 ? "Bottom" : "Middle"
        let column = p.x == 0 ? "left" : p.x == 1 ? "right" : "center"
        return p == CGPoint(x: 0.5, y: 0.5) ? "Center" : "\(row) \(column)"
    }
}
