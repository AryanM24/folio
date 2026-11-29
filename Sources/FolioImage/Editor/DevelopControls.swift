import FolioKit
import SwiftUI
import UniformTypeIdentifiers

/// The top of the Adjust panel for camera RAW and HDR files: RAW development
/// (`EditRecipe.raw`) and whether to keep the extended range (`EditRecipe.hdr`).
struct DevelopControls: View {
    let model: ImageEditorModel

    private var isRAW: Bool { model.document.source.type.conforms(to: .rawImage) }
    private var isHDR: Bool { model.document.source.hasGainMap || model.document.source.usesHDRTransfer }

    var body: some View {
        if isRAW {
            InspectorSection("RAW") {
                VStack(spacing: 16) {
                    slider("Exposure", \.rawSettings.exposure, -4...4, step: 0.05, format: { String(format: "%+.2f EV", $0) })
                    optional("Temperature", \.temperature, 2000...12000, auto: 5500, step: 50, format: { "\(Int($0)) K" })
                    optional("Tint", \.tint, -150...150, auto: 0, step: 1, format: { "\(Int($0))" })
                    slider("Boost", \.rawSettings.boost, 0...1, defaultValue: 1)
                    optional("Shadow boost", \.shadowBoost, 0...2, auto: 1)
                    optional("Contrast", \.contrast, 0...1, auto: 0.5)
                    optional("Local tone map", \.localToneMap, 0...1, auto: 0.5)
                    optional("Sharpness", \.sharpness, 0...1, auto: 0.5)
                    optional("Detail", \.detail, 0...1, auto: 0.5)
                    optional("Noise reduction", \.luminanceNoiseReduction, 0...1, auto: 0.5)
                    optional("Color noise reduction", \.colorNoiseReduction, 0...1, auto: 0.5)
                    optional("Moiré reduction", \.moireReduction, 0...1, auto: 0.5)
                    slider("HDR headroom", \.rawSettings.extendedDynamicRange, 0...2)
                }
                Text("Sliders marked Auto use the camera's setting; double-click one to go back to it.")
                    .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        if isHDR || isRAW {
            InspectorSection("HDR") {
                Toggle(
                    "Keep HDR",
                    isOn: Binding(
                        get: { model.recipe.hdr == .keepIfPresent },
                        set: { keep in
                            model.commit(keep ? "Keep HDR" : "Tone Map to SDR") { $0.hdr = keep ? .keepIfPresent : .toneMapToSDR }
                        })
                )
                .toggleStyle(.hero)
                .help("Save the extended range when the file has it; off tone-maps to standard range")
            }
        }
    }

    private func slider(
        _ title: String, _ keyPath: WritableKeyPath<EditRecipe, Double>, _ range: ClosedRange<Double>, step: Double = 0.01,
        defaultValue: Double = 0, format: @escaping (Double) -> String = percent
    ) -> some View {
        RecipeSlider(model: model, title: title, keyPath: keyPath, range: range, step: step, defaultValue: defaultValue, format: format)
    }

    /// A camera setting that is `nil` (Auto) until moved; resetting it goes back to Auto.
    private func optional(
        _ title: String, _ key: WritableKeyPath<RAWSettings, Double?>, _ range: ClosedRange<Double>, auto: Double, step: Double = 0.01,
        format: @escaping (Double) -> String = percent
    ) -> some View {
        let model = model
        return RecipeSlider(
            model: model, title: title, keyPath: \EditRecipe.rawSettings[value: key, auto: auto], range: range, step: step,
            defaultValue: auto, format: { model.recipe.raw?[keyPath: key] == nil ? "Auto" : format($0) })
    }
}

nonisolated private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

nonisolated extension EditRecipe {
    /// RAW settings for editing: made on the first change, dropped again at the defaults.
    var rawSettings: RAWSettings {
        get { raw ?? RAWSettings() }
        set { raw = newValue == RAWSettings() ? nil : newValue }
    }
}

nonisolated extension RAWSettings {
    /// An optional setting as a slider value: `auto` while it's `nil`, and back to `nil` at `auto`.
    subscript(value key: WritableKeyPath<RAWSettings, Double?>, auto auto: Double) -> Double {
        get { self[keyPath: key] ?? auto }
        set { self[keyPath: key] = newValue == auto ? nil : newValue }
    }
}
