import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Bindings from inspector controls to the inspected clip. Every write goes through
// `updateClips`, so it’s undoable; sliders wrap their drag in a gesture (one undo step).
extension TimelineEditor {
    /// The playhead as an offset into `clip`, where keyframes are read and written.
    func offset(in clip: Clip) -> Time { min(max(.zero, playhead - clip.start), clip.duration) }

    func binding<V>(_ name: String, default fallback: V, get: @escaping (Clip) -> V, set: @escaping (inout Clip, V) -> Void) -> Binding<V> {
        Binding(
            get: { self.inspectedClip.map(get) ?? fallback },
            set: { value in
                guard let id = self.inspectedClip?.id else { return }
                self.updateClips(name, [id]) { set(&$0, value) }
            })
    }

    /// A keyframed value at the playhead. With keyframes, a change sets one there;
    /// without, it changes the constant.
    func keyframed<V: Interpolatable>(_ name: String, _ path: WritableKeyPath<Clip, Keyframed<V>>, default fallback: V) -> Binding<V> {
        binding(
            name, default: fallback, get: { clip in clip[keyPath: path].value(at: self.offset(in: clip)) },
            set: { clip, value in
                let at = self.offset(in: clip)
                if clip[keyPath: path].isAnimated { clip[keyPath: path].set(value, at: at) } else { clip[keyPath: path].setConstant(value) }
            })
    }

    func hasKeyframe<V>(_ path: KeyPath<Clip, Keyframed<V>>) -> Bool {
        guard let clip = inspectedClip else { return false }
        let at = offset(in: clip)
        return clip[keyPath: path].keys.contains { $0.time == at }
    }

    /// The ◆ button: adds a keyframe at the playhead, or removes the one there.
    func toggleKeyframe<V>(_ path: WritableKeyPath<Clip, Keyframed<V>>) {
        guard let clip = inspectedClip else { return }
        let at = offset(in: clip)
        let has = hasKeyframe(path)
        updateClips(has ? "Remove Keyframe" : "Add Keyframe", [clip.id]) { c in
            if has { c[keyPath: path].removeKey(at: at) } else { c[keyPath: path].set(c[keyPath: path].value(at: at), at: at) }
        }
    }

    /// Slider drags as one undo step.
    func editing(_ name: String) -> (Bool) -> Void {
        { began in began ? self.store.beginGesture(name) : self.store.endGesture() }
    }

    // MARK: Effects

    var colorAdjustments: ColorAdjustments {
        inspectedClip?.effects.lazy.compactMap { effect -> ColorAdjustments? in
            if case .color(let a) = effect.kind { return a }
            return nil
        }.first ?? ColorAdjustments()
    }

    func color(_ name: String, _ path: WritableKeyPath<ColorAdjustments, Double>) -> Binding<Double> {
        binding(
            name, default: ColorAdjustments()[keyPath: path], get: { _ in self.colorAdjustments[keyPath: path] },
            set: { clip, value in
                var adjustments = self.colorAdjustments
                adjustments[keyPath: path] = value
                if let i = clip.effects.firstIndex(where: { effect in
                    if case .color = effect.kind { return true }
                    return false
                }) {
                    clip.effects[i].kind = .color(adjustments)
                } else {
                    clip.effects.insert(Effect(.color(adjustments)), at: 0)
                }
            })
    }

    var look: Look? {
        inspectedClip?.effects.lazy.compactMap { effect -> Look? in
            if case .look(let l, _) = effect.kind { return l }
            return nil
        }.first
    }

    func setLook(_ look: Look?) {
        guard let id = inspectedClip?.id else { return }
        updateClips("Change Look", [id]) { clip in
            clip.effects.removeAll { effect in
                if case .look = effect.kind { return true }
                return false
            }
            if let look { clip.effects.append(Effect(.look(look))) }
        }
    }

    func addEffect(_ kind: EffectKind) {
        guard let id = inspectedClip?.id else { return NSSound.beep() }
        updateClips("Add Effect", [id]) { $0.effects.append(Effect(kind)) }
    }

    func chooseLUT() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "cube") ?? .data]
        panel.message = "Choose a .cube LUT"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let lut = LUTReference(
            name: url.deletingPathExtension().lastPathComponent, path: url.path(percentEncoded: false), bookmark: try? url.bookmarkData())
        addEffect(.lut(lut))
    }

    func removeEffect(_ id: EffectID) {
        guard let clip = inspectedClip?.id else { return }
        updateClips("Remove Effect", [clip]) { $0.effects.removeAll { $0.id == id } }
    }

    func setEffectEnabled(_ id: EffectID, _ on: Bool) {
        guard let clip = inspectedClip?.id else { return }
        updateClips(on ? "Turn On Effect" : "Turn Off Effect", [clip]) { c in
            if let i = c.effects.firstIndex(where: { $0.id == id }) { c.effects[i].isEnabled = on }
        }
    }

    // MARK: Captions

    func captionBinding<V>(_ name: String, _ path: WritableKeyPath<CaptionTrack, V>, default fallback: V) -> Binding<V> {
        Binding(
            get: { self.project.captions.first?[keyPath: path] ?? fallback },
            set: { value in self.perform(name) { p in if p.captions.isEmpty == false { p.captions[0][keyPath: path] = value } } })
    }

    func setCueText(_ id: CaptionID, _ text: String) {
        perform("Edit Caption") { p in
            for c in p.captions.indices {
                if let i = p.captions[c].cues.firstIndex(where: { $0.id == id }) {
                    p.captions[c].cues[i].text = text
                    // Typed text replaces the word timings it came from.
                    p.captions[c].cues[i].words = []
                }
            }
        }
    }

    func applyCaptionPreset(_ preset: CaptionPreset) {
        perform("Caption Look") { p in
            if p.captions.isEmpty == false { preset.apply(to: &p.captions[0].style) }
        }
    }

    func importCaptions() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["srt", "vtt", "ass", "ssa"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let cues = try CaptionFiles.parse(String(contentsOf: url, encoding: .utf8))
            perform("Import Captions") { p in
                if p.captions.isEmpty { p.captions.append(CaptionTrack()) }
                p.captions[0].cues += cues.map(\.captionCue)
            }
        } catch {
            report(error, title: "Couldn’t read “\(url.lastPathComponent)”")
        }
    }
}

nonisolated extension EffectKind {
    var title: String {
        switch self {
        case .color: "Color"
        case .look(let look, _): "Look: \(look.rawValue.capitalized)"
        case .lut(let lut): "LUT: \(lut.name)"
        case .vignette: "Vignette"
        case .sharpen: "Sharpen"
        case .blur: "Blur"
        case .grain: "Film Grain"
        case .chromaKey: "Green Screen"
        case .removeBackground(let s): s == .people ? "Remove Background (People)" : "Remove Background (Subject)"
        case .redact(let regions): "Blur Faces (\(regions.count))"
        case .stabilize: "Stabilize"
        case .denoise: "Denoise"
        case .grade: "Grade"
        case .letterbox(let aspect, _): "Letterbox \(String(format: "%.2f", aspect)):1"
        case .stylize(let s): s.kind.title
        }
    }
}

extension RGBA {
    init(_ color: Color) {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .white
        self.init(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: c.alphaComponent)
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
}

nonisolated extension StyleEffect.Kind {
    var title: String {
        switch self {
        case .glow: "Glow"
        case .posterize: "Posterize"
        case .pixelate: "Pixelate"
        case .halftone: "Halftone"
        case .vhs: "VHS"
        case .chromaticAberration: "Chromatic Aberration"
        case .mirror: "Mirror"
        case .invert: "Invert"
        case .blackAndWhite: "Black & White"
        case .edge: "Edges"
        case .noiseReduction: "Noise Reduction"
        case .lumaKey: "Luma Key"
        }
    }
}
