import FolioKit
import SwiftUI

extension ImageEditorModel {
    /// The file is an SVG, so it can be drawn again at another size.
    var canResizeSVG: Bool { document.source.svgData != nil }

    /// Draw the SVG again with `longEdge` pixels on its long side. Before any edit it
    /// only changes how the file opened; after edits it's one undo step, and the edits
    /// (in pixels of the old size) are scaled to the new one.
    func reopenSVG(longEdge: Int) {
        guard canResizeSVG, let svg = document.source.svgData else { return }
        let old = document.source.pixelSize
        runBusy("Drawing the SVG…") {
            do {
                let source = try await offCooperativePool { try SourceImage(data: svg, svgLongEdge: longEdge) }
                if self.isEdited {
                    let new = source.pixelSize
                    let k = max(new.width, new.height) / max(1, max(old.width, old.height))
                    self.replaceBase(source, recipe: self.document.recipe.scaled(by: k), actionName: "SVG Size")
                } else {
                    self.document.replace(source: source, recipe: self.document.recipe)
                }
                self.zoomToFit()
                self.requestRender()
            } catch {
                self.show(error, title: "Couldn’t draw the SVG at that size")
            }
        }
    }
}

/// "Open at N px": SVGs are drawn into pixels on open, so ask how many.
struct SVGSizeSheet: View {
    let model: ImageEditorModel
    @State private var longEdge = SourceImage.svgLongEdge
    @Environment(\.dismiss) private var dismiss

    static let presets = [1024, 2048, 4096, 8192]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.isEdited ? "SVG size" : "Open SVG").font(.system(size: 13, weight: .semibold)).foregroundStyle(Hero.foreground)
            Text(
                model.isEdited
                    ? "Folio edits SVGs as pixels. Draw it again at another size; your edits are scaled to match."
                    : "Folio edits SVGs as pixels. Choose how large to draw it; the long side gets this many pixels."
            )
            .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("Long side", value: $longEdge, format: .number).textFieldStyle(.hero)
                    .accessibilityLabel("Long side in pixels")
                Text("px").font(.system(size: 12)).foregroundStyle(Hero.muted)
            }
            HStack(spacing: 6) {
                ForEach(Self.presets, id: \.self) { px in
                    Button("\(px)") { longEdge = px }
                        .buttonStyle(.hero(longEdge == px ? .secondary : .ghost, size: .sm, fullWidth: true, isSelected: longEdge == px))
                }
            }
            HStack {
                Spacer()
                Button("Keep \(Int(max(model.source.pixelSize.width, model.source.pixelSize.height))) px") { dismiss() }
                    .buttonStyle(.hero(.tertiary, size: .sm))
                    .keyboardShortcut(.cancelAction)
                Button("\(model.isEdited ? "Draw" : "Open") at \(longEdge) px") {
                    model.reopenSVG(longEdge: longEdge)
                    dismiss()
                }
                .buttonStyle(.hero(.primary, size: .sm))
                .keyboardShortcut(.defaultAction)
                .disabled(longEdge < 16 || longEdge > 16_384)
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(Hero.overlay)
    }
}
