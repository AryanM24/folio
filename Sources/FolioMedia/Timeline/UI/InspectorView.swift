import FolioKit
import SwiftUI

/// The right-hand inspector: one tab per aspect of the selected clip, or the project
/// settings when nothing is selected.
struct InspectorView: View {
    let editor: TimelineEditor

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(InspectorTab.allCases, id: \.self) { tab in
                    Button {
                        editor.inspectorTab = tab
                    } label: {
                        Image(systemName: tab.symbol)
                    }
                    .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true, isSelected: editor.inspectorTab == tab))
                    .help(tab.title)
                    .accessibilityLabel(tab.title)
                    .accessibilityAddTraits(editor.inspectorTab == tab ? .isSelected : [])
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) { Rectangle().fill(Hero.separator).frame(height: 1) }
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(heading).font(.system(size: 15, weight: .semibold)).foregroundStyle(Hero.foreground).lineLimit(1)
                    content
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
        }
        .background(Hero.surface)
        .overlay(alignment: .leading) { Rectangle().fill(Hero.separator).frame(width: 1) }
    }

    private var heading: String {
        guard let clip = editor.inspectedClip else {
            return editor.selection.count > 1
                ? "\(editor.selection.count) clips" : editor.inspectorTab == .captions ? "Captions" : "Project"
        }
        if case .title(let t) = clip.content { return t.text.isEmpty ? "Title" : t.text }
        return clip.name ?? clip.sourceID.flatMap(editor.project.source)?.name ?? "Clip"
    }

    @ViewBuilder private var content: some View {
        switch editor.inspectorTab {
        case .captions: CaptionsInspector(editor: editor)
        case _ where editor.inspectedClip == nil:
            if editor.selection.count > 1 {
                Text("Select one clip to change it. Speed, transitions and the Tools menu work on all of them.")
                    .font(.system(size: 12)).foregroundStyle(Hero.muted)
                SpeedInspector(editor: editor)
            } else {
                ProjectInspector(editor: editor)
            }
        case .video: VideoInspector(editor: editor)
        case .color: ColorInspector(editor: editor)
        case .audio: AudioInspector(editor: editor)
        case .speed: SpeedInspector(editor: editor)
        case .text: TextInspector(editor: editor)
        }
    }
}

extension InspectorTab {
    var symbol: String {
        switch self {
        case .video: "rectangle.dashed"
        case .color: "circle.lefthalf.filled"
        case .audio: "waveform"
        case .speed: "gaugemedium.with.needle.67percent"
        case .text: "textformat"
        case .captions: "captions.bubble"
        }
    }
}

/// A slider with an optional ◆ keyframe button beside its label.
struct InspectorSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step = 0.01
    var format: (Double) -> String = { String(format: "%.2f", $0) }
    var keyframe: (isSet: Bool, toggle: () -> Void)?
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            HeroSlider(label, value: $value, in: range, step: step, format: format, onEditingChanged: onEditingChanged)
            if let keyframe {
                Button(action: keyframe.toggle) { Image(systemName: keyframe.isSet ? "diamond.fill" : "diamond") }
                    .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true, isSelected: keyframe.isSet))
                    .help(keyframe.isSet ? "Remove keyframe at the playhead" : "Add keyframe at the playhead")
                    .accessibilityLabel("\(label) keyframe")
            }
        }
    }
}

func note(_ text: String) -> some View {
    Text(text).font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
}

// MARK: - Project

private struct ProjectInspector: View {
    let editor: TimelineEditor

    var body: some View {
        InspectorSection("Canvas") {
            Picker(
                "Shape", selection: Binding(get: { editor.project.settings.canvas.aspect }, set: { if let p = $0 { editor.setCanvas(p) } })
            ) {
                ForEach(AspectPreset.allCases, id: \.self) { Text("\($0.rawValue)  \($0.name)").tag(Optional($0)) }
                if editor.project.settings.canvas.aspect == nil { Text("Custom").tag(AspectPreset?.none) }
            }
            note(
                "\(editor.project.settings.canvas.width) × \(editor.project.settings.canvas.height), \(editor.rate.description) fps. Clips fit inside; change a clip’s Fit to fill the frame."
            )
        }
        InspectorSection("Tracks") {
            ForEach(Array(editor.project.tracks.enumerated()), id: \.element.id) { t, track in
                HStack {
                    Text(track.name).font(.system(size: 13, weight: .medium))
                    Text(track.kind.rawValue.capitalized).font(.system(size: 12)).foregroundStyle(Hero.muted)
                    Spacer()
                    Text("\(track.clips.count) clips").font(.system(size: 12)).foregroundStyle(Hero.muted)
                    if t > 0 && track.clips.isEmpty {
                        Button {
                            editor.perform("Remove Track") { try $0.removeTrack(track.id) }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Hero.muted)
                        .accessibilityLabel("Remove track \(track.name)")
                    }
                }
            }
            HStack {
                Button("Video Track", systemImage: "plus") { editor.addTrack(.video) }
                Button("Audio Track", systemImage: "plus") { editor.addTrack(.audio) }
            }
            .buttonStyle(.hero(.tertiary, size: .sm))
        }
        InspectorSection("Markers") {
            if editor.project.markers.isEmpty {
                note("Press M to drop a marker at the playhead. Chapter markers become chapters in the exported movie.")
            }
            ForEach(editor.project.markers) { marker in
                MarkerRow(editor: editor, marker: marker)
            }
            HStack {
                Button("Marker", systemImage: "flag") { editor.addMarker() }
                Button("Chapter", systemImage: "bookmark") { editor.addMarker(kind: .chapter) }
                Button("Range", systemImage: "rectangle.and.pencil.and.ellipsis") { editor.addRangeMarker() }
                    .disabled(editor.rangeSelection == nil)
                    .help("Shift-drag the ruler to pick a range first")
            }
            .buttonStyle(.hero(.tertiary, size: .sm))
        }
    }
}

private struct MarkerRow: View {
    let editor: TimelineEditor
    let marker: Marker
    @State private var name = ""

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: marker.kind == .chapter ? "bookmark.fill" : "flag.fill")
                .foregroundStyle(marker.kind == .chapter ? Hero.accent : Hero.muted)
            Button(Timecode.ruler(marker.time.seconds, step: 1)) { editor.seek(to: marker.time) }
                .buttonStyle(.plain).monospacedDigit().foregroundStyle(Hero.accentSoftForeground)
            if let duration = marker.duration {
                Text("+\(String(format: "%.1f", duration.seconds)) s").monospacedDigit().foregroundStyle(Hero.muted)
            }
            Button {
                editor.setMarkerDuration(marker.id, marker.duration == nil ? (editor.rangeSelection?.duration ?? Time(seconds: 1)) : nil)
            } label: {
                Image(systemName: marker.duration == nil ? "arrow.left.and.right" : "arrow.left.and.right.square.fill")
            }
            .buttonStyle(.plain).foregroundStyle(Hero.muted)
            .help(marker.duration == nil ? "Make this a range marker" : "Make this a point marker")
            .accessibilityLabel("Toggle range for marker \(marker.name)")
            TextField("Name", text: $name).textFieldStyle(.plain)
                .onSubmit { editor.renameMarker(marker.id, to: name) }
            Button {
                editor.removeMarker(marker.id)
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain).foregroundStyle(Hero.muted)
            .accessibilityLabel("Delete marker \(marker.name)")
        }
        .font(.system(size: 12))
        .onAppear { name = marker.name }
        .onChange(of: marker.name) { name = marker.name }
    }
}

extension AspectPreset {
    var name: String {
        switch self {
        case .widescreen: "Widescreen"
        case .vertical: "Vertical (Reels, TikTok, Shorts)"
        case .square: "Square"
        case .portrait: "Portrait"
        case .standard: "Standard"
        case .cinema: "Cinema"
        }
    }
}

// MARK: - Video

private struct VideoInspector: View {
    let editor: TimelineEditor

    var body: some View {
        if let clip = editor.inspectedClip,
            editor.project.location(of: clip.id).map({ editor.project.tracks[$0.track].kind.isVisual }) == true
        {
            InspectorSection("Fit") {
                Picker(
                    "Fit",
                    selection: editor.binding(
                        "Change Fit", default: Transform.Fit.fit, get: { $0.transform.fit }, set: { $0.transform.fit = $1 })
                ) {
                    Text("Fit").tag(Transform.Fit.fit)
                    Text("Fill").tag(Transform.Fit.fill)
                    Text("Stretch").tag(Transform.Fit.stretch)
                    Text("Actual size").tag(Transform.Fit.none)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Toggle(
                    "Blurred background",
                    isOn: editor.binding(
                        "Change Background", default: false, get: { $0.transform.backdrop != nil },
                        set: { $0.transform.backdrop = $1 ? .blurred(radius: 0.05) : nil })
                )
                .toggleStyle(.hero)
            }
            InspectorSection("Transform") {
                slider("Position X", \.transform.position, range: -1...1, get: \.x, set: { $0.x = $1 })
                slider("Position Y", \.transform.position, range: -1...1, get: \.y, set: { $0.y = $1 })
                InspectorSlider(
                    label: "Scale", value: editor.keyframed("Scale", \.transform.scale, default: 1), range: 0.1...4,
                    format: { "\(Int(($0 * 100).rounded())) %" },
                    keyframe: (editor.hasKeyframe(\.transform.scale), { editor.toggleKeyframe(\.transform.scale) }),
                    onEditingChanged: editor.editing("Scale"))
                InspectorSlider(
                    label: "Rotation", value: editor.keyframed("Rotate", \.transform.rotation, default: 0), range: -180...180, step: 1,
                    format: { "\(Int($0.rounded()))°" },
                    keyframe: (editor.hasKeyframe(\.transform.rotation), { editor.toggleKeyframe(\.transform.rotation) }),
                    onEditingChanged: editor.editing("Rotate"))
                InspectorSlider(
                    label: "Opacity", value: editor.keyframed("Change Opacity", \.transform.opacity, default: 1), range: 0...1,
                    format: { "\(Int(($0 * 100).rounded())) %" },
                    keyframe: (editor.hasKeyframe(\.transform.opacity), { editor.toggleKeyframe(\.transform.opacity) }),
                    onEditingChanged: editor.editing("Change Opacity"))
                InspectorSlider(
                    label: "Blur", value: editor.keyframed("Change Blur", \.transform.blurValue, default: 0), range: 0...0.1,
                    format: { "\(Int(($0 * 1000).rounded()) / 10) %" },
                    keyframe: (editor.hasKeyframe(\.transform.blurValue), { editor.toggleKeyframe(\.transform.blurValue) }),
                    onEditingChanged: editor.editing("Change Blur"))
                Picker(
                    "Blend",
                    selection: editor.binding(
                        "Change Blend Mode", default: BlendMode?.none, get: { $0.transform.blendMode }, set: { $0.transform.blendMode = $1 }
                    )
                ) {
                    Text("Normal").tag(BlendMode?.none)
                    ForEach(BlendMode.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                Menu("Easing at playhead") {
                    ForEach(Interpolation.allCases, id: \.self) { curve in
                        Button(curve.title) { editor.setEasing(curve) }
                    }
                }
                .disabled(!editor.hasAnyKeyframe)
                HStack {
                    Toggle(
                        "Flip horizontal",
                        isOn: editor.binding(
                            "Flip", default: false, get: { $0.transform.flipHorizontal }, set: { $0.transform.flipHorizontal = $1 }))
                    Toggle(
                        "Flip vertical",
                        isOn: editor.binding(
                            "Flip", default: false, get: { $0.transform.flipVertical }, set: { $0.transform.flipVertical = $1 }))
                }
                .font(.system(size: 12))
                if clip.transform.isIdentity == false {
                    Button("Reset Transform") { editor.updateClips("Reset Transform", [clip.id]) { $0.transform = Transform() } }
                        .buttonStyle(.hero(.tertiary, size: .sm))
                }
            }
            InspectorSection("Crop") {
                crop("Top", \.top)
                crop("Bottom", \.bottom)
                crop("Left", \.left)
                crop("Right", \.right)
            }
            MasksSection(editor: editor, clip: clip)
            ClipSection(editor: editor, clip: clip)
            TransitionSection(editor: editor, clip: clip)
        } else if editor.inspectedClip != nil {
            note("Sound clips have no picture. See the Audio tab.")
            if let clip = editor.inspectedClip { TransitionSection(editor: editor, clip: clip) }
        }
    }

    /// One axis of the keyframed position.
    private func slider(
        _ label: String, _ path: WritableKeyPath<Clip, Keyframed<Vec2>>, range: ClosedRange<Double>, get: KeyPath<Vec2, Double>,
        set: @escaping (inout Vec2, Double) -> Void
    ) -> some View {
        let whole = editor.keyframed("Move", path, default: .zero)
        let axis = Binding(
            get: { whole.wrappedValue[keyPath: get] },
            set: { v in
                var p = whole.wrappedValue
                set(&p, v)
                whole.wrappedValue = p
            })
        return InspectorSlider(
            label: label, value: axis, range: range, format: { String(format: "%+.2f", $0) },
            keyframe: (editor.hasKeyframe(path), { editor.toggleKeyframe(path) }), onEditingChanged: editor.editing("Move"))
    }

    private func crop(_ label: String, _ edge: WritableKeyPath<Insets, Double>) -> some View {
        let whole = editor.keyframed("Crop", \.transform.crop, default: .zero)
        let value = Binding(
            get: { whole.wrappedValue[keyPath: edge] },
            set: { v in
                var insets = whole.wrappedValue
                insets[keyPath: edge] = v
                whole.wrappedValue = insets
            })
        return InspectorSlider(
            label: label, value: value, range: 0...0.45, format: { "\(Int(($0 * 100).rounded())) %" },
            onEditingChanged: editor.editing("Crop"))
    }
}

/// Length, link and media of the clip, and the multicam angles when it belongs to a group.
private struct ClipSection: View {
    let editor: TimelineEditor
    let clip: Clip
    @State private var seconds = 0.0

    var body: some View {
        InspectorSection("Clip") {
            HStack {
                Text("Duration").font(.system(size: 12)).foregroundStyle(Hero.muted)
                TextField("Seconds", value: $seconds, format: .number.precision(.fractionLength(0...3))).textFieldStyle(.hero).frame(
                    width: 80
                )
                .onSubmit { editor.perform("Change Duration") { try $0.setDuration(clip.id, to: Time(seconds: max(0.01, seconds))) } }
                Text("s").foregroundStyle(Hero.muted)
            }
            HStack {
                Button(clip.groupID == nil ? "Link" : "Unlink") { clip.groupID == nil ? editor.linkSelection() : editor.unlinkSelection() }
                    .disabled(clip.groupID == nil && editor.selection.count < 2)
                Button("Replace Media…") { editor.replaceMedia() }.disabled(clip.sourceID == nil)
            }
            .buttonStyle(.hero(.tertiary, size: .sm))
            if let group = editor.project.multicam(of: clip.id) {
                Text("\(group.name): angle \(clip.multicam?.angle ?? "")").font(.system(size: 12)).foregroundStyle(Hero.muted)
                ForEach(group.members.filter(\.hasPicture), id: \.label) { member in
                    Button(member.label) { editor.switchAngle(member.label) }
                        .buttonStyle(.hero(clip.multicam?.angle == member.label ? .primary : .tertiary, size: .sm))
                }
                Text(
                    editor.rangeSelection == nil
                        ? "Switches this clip's stretch. Shift-drag the ruler to pick another." : "Switches the range picked on the ruler."
                )
                .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
                Button("Dissolve Group") { editor.dissolveMulticam() }.buttonStyle(.hero(.ghost, size: .sm))
            }
        }
        .onAppear { seconds = clip.duration.seconds }
        .onChange(of: clip.duration) { seconds = clip.duration.seconds }
    }
}

extension Interpolation {
    var title: String {
        switch self {
        case .linear: "Linear"
        case .easeIn: "Ease In"
        case .easeOut: "Ease Out"
        case .easeInOut: "Ease In and Out"
        case .easeInCubic: "Ease In (strong)"
        case .easeOutCubic: "Ease Out (strong)"
        case .easeInOutCubic: "Ease In and Out (strong)"
        case .hold: "Hold"
        }
    }
}

private struct TransitionSection: View {
    let editor: TimelineEditor
    let clip: Clip

    var body: some View {
        InspectorSection("Transitions") {
            row("In", clip.transitionIn, edge: .start)
            row("Out", clip.transitionOut, edge: .end)
            note("A transition between two clips plays across the cut and uses media beyond each edge.")
        }
    }

    private func row(_ label: String, _ current: ClipTransition?, edge: TrimEdge) -> some View {
        HStack {
            Text(label).font(.system(size: 13, weight: .medium)).frame(width: 32, alignment: .leading)
            Picker(
                label,
                selection: Binding(
                    get: { current?.kind },
                    set: { kind in
                        let duration = current?.duration ?? Time(value: 1, timescale: 1)
                        editor.perform(kind == nil ? "Remove Transition" : "Change Transition") { p in
                            _ = try p.setTransition(kind.map { ClipTransition(kind: $0, duration: duration) }, on: clip.id, edge: edge)
                        }
                    })
            ) {
                Text("None").tag(ClipTransition.Kind?.none)
                ForEach(ClipTransition.Kind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            .labelsHidden()
            if let current {
                Stepper(
                    String(format: "%.1f s", current.duration.seconds), onIncrement: { resize(current, edge, by: 0.25) },
                    onDecrement: { resize(current, edge, by: -0.25) }
                )
                .font(.system(size: 12)).monospacedDigit()
            }
        }
    }

    private func resize(_ t: ClipTransition, _ edge: TrimEdge, by seconds: Double) {
        var next = t
        next.duration = max(editor.rate.frameDuration, editor.rate.snap(Time(seconds: t.duration.seconds + seconds)))
        editor.perform("Change Transition") { _ = try $0.setTransition(next, on: clip.id, edge: edge) }
    }
}

// MARK: - Color and effects

private struct ColorInspector: View {
    let editor: TimelineEditor

    var body: some View {
        if let clip = editor.inspectedClip {
            InspectorSection("Look") {
                Picker("Look", selection: Binding(get: { editor.look }, set: { editor.setLook($0) })) {
                    Text("None").tag(Look?.none)
                    ForEach(Look.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
                }
                .labelsHidden()
            }
            InspectorSection("Color") {
                adjust("Exposure", \.exposure, -2...2, { String(format: "%+.1f EV", $0) })
                adjust("Contrast", \.contrast, 0.5...1.5)
                adjust("Saturation", \.saturation, 0...2)
                adjust("Vibrance", \.vibrance, -1...1)
                adjust("Temperature", \.temperature, 2500...10_000, { "\(Int($0)) K" }, step: 50)
                adjust("Tint", \.tint, -100...100, { String(Int($0)) }, step: 1)
                adjust("Highlights", \.highlights, 0...1)
                adjust("Shadows", \.shadows, 0...1)
                if editor.colorAdjustments.isNeutral == false {
                    Button("Reset Color") {
                        editor.updateClips("Reset Color", [clip.id]) { c in
                            c.effects.removeAll { effect in
                                if case .color = effect.kind { return true }
                                return false
                            }
                        }
                    }
                    .buttonStyle(.hero(.tertiary, size: .sm))
                }
            }
            HueCurveSection(editor: editor)
            MatchColorSection(editor: editor)
            InspectorSection("Effects") {
                ForEach(clip.effects) { effect in
                    EffectRow(editor: editor, clip: clip, effect: effect)
                }
                Menu("Add Effect") {
                    Button("Vignette") { editor.addEffect(.vignette()) }
                    Button("Sharpen") { editor.addEffect(.sharpen()) }
                    Button("Blur") { editor.addEffect(.blur()) }
                    Button("Film Grain") { editor.addEffect(.grain()) }
                    Button("Green Screen") { editor.addEffect(.chromaKey(ChromaKey())) }
                    Button("Denoise") { editor.addEffect(.denoise()) }
                    Menu("Stylize") {
                        ForEach(StyleEffect.Kind.allCases.filter { $0 != .lumaKey && $0 != .noiseReduction }, id: \.self) { kind in
                            Button(kind.title) { editor.addEffect(.stylize(StyleEffect(kind))) }
                        }
                    }
                    Button("Luma Key") { editor.addEffect(.stylize(StyleEffect(.lumaKey))) }
                    Button("Noise Reduction") { editor.addEffect(.stylize(StyleEffect(.noiseReduction))) }
                    Divider()
                    Button("LUT…") { editor.chooseLUT() }
                }
                .fixedSize()
                note("Background removal, stabilizing and face blur are in the Tools menu: they analyse the clip first.")
            }
        } else {
            note("Select a clip to change its color.")
        }
    }

    private func adjust(
        _ label: String, _ path: WritableKeyPath<ColorAdjustments, Double>, _ range: ClosedRange<Double>,
        _ format: @escaping (Double) -> String = { String(format: "%.2f", $0) }, step: Double = 0.01
    ) -> some View {
        InspectorSlider(
            label: label, value: editor.color("Adjust \(label)", path), range: range, step: step, format: format,
            onEditingChanged: editor.editing("Adjust \(label)"))
    }
}

// MARK: - Audio

private struct AudioInspector: View {
    let editor: TimelineEditor

    var body: some View {
        if let clip = editor.inspectedClip, clip.content.usesSourceTime {
            InspectorSection("Level") {
                InspectorSlider(
                    label: "Volume", value: decibels, range: -60...12, step: 0.5, format: { String(format: "%+.1f dB", $0) },
                    keyframe: (editor.hasKeyframe(\.audio.volume), { editor.toggleKeyframe(\.audio.volume) }),
                    onEditingChanged: editor.editing("Change Volume"))
                InspectorSlider(
                    label: "Pan", value: editor.keyframed("Pan", \.audio.pan, default: 0), range: -1...1,
                    format: { $0 == 0 ? "Centre" : $0 < 0 ? "L \(Int(-$0 * 100))" : "R \(Int($0 * 100))" },
                    keyframe: (editor.hasKeyframe(\.audio.pan), { editor.toggleKeyframe(\.audio.pan) }),
                    onEditingChanged: editor.editing("Pan"))
            }
            InspectorSection("Fades") {
                fade("Fade in", \.audio.fadeIn)
                fade("Fade out", \.audio.fadeOut)
            }
            InspectorSection("Cleanup") {
                Toggle(
                    "Isolate voice",
                    isOn: Binding(
                        get: { clip.audio.isolateVoice },
                        set: { on in
                            if on {
                                editor.isolateVoice()
                            } else {
                                editor.updateClips("Isolate Voice", [clip.id]) { $0.audio.isolateVoice = false }
                            }
                        })
                )
                .toggleStyle(.hero)
                Toggle(
                    "Reduce noise",
                    isOn: Binding(get: { (clip.audio.noiseReduction ?? 0) > 0 }, set: { editor.reduceNoise($0 ? 0.5 : nil) })
                )
                .toggleStyle(.hero)
                .help("Turns down steady background noise such as hiss, hum and fans, without boosting anything")
                if let amount = clip.audio.noiseReduction, amount > 0 {
                    HStack(spacing: 6) {
                        ForEach([("Light", 0.3), ("Medium", 0.5), ("Strong", 0.8)], id: \.0) { name, value in
                            Button(name) { editor.reduceNoise(value) }
                                .buttonStyle(.hero(.tertiary, size: .sm, fullWidth: true, isSelected: abs(amount - value) < 0.05))
                        }
                    }
                }
                Toggle(
                    "Play sound",
                    isOn: editor.binding("Mute Clip", default: true, get: { $0.audio.isEnabled }, set: { $0.audio.isEnabled = $1 })
                )
                .toggleStyle(.hero)
                if let t = editor.project.location(of: clip.id)?.track, editor.project.tracks[t].kind == .audio {
                    Toggle(
                        "Lower under speech (ducking)",
                        isOn: Binding(
                            get: { editor.project.tracks[t].ducking != nil },
                            set: { on in editor.perform("Ducking") { $0.tracks[t].ducking = on ? Ducking() : nil } })
                    )
                    .toggleStyle(.hero)
                } else {
                    Button("Detach Audio", systemImage: "rectangle.split.1x2") { editor.detachAudio() }
                        .buttonStyle(.hero(.tertiary, size: .sm))
                }
            }
        } else {
            note("Select a video or sound clip to change its sound.")
        }
    }

    private var decibels: Binding<Double> {
        let gain = editor.keyframed("Change Volume", \.audio.volume, default: 1)
        return Binding(
            get: { 20 * log10(max(0.001, gain.wrappedValue)) },
            set: { gain.wrappedValue = $0 <= -60 ? 0 : AudioSettings.gain(decibels: $0) })
    }

    private func fade(_ label: String, _ path: WritableKeyPath<Clip, Time>) -> some View {
        let value = editor.binding(
            label, default: 0.0, get: { $0[keyPath: path].seconds },
            set: { clip, v in
                clip[keyPath: path] = min(clip.duration, self.editor.rate.snap(Time(seconds: v)))
            })
        return InspectorSlider(
            label: label, value: value, range: 0...5, step: 0.1, format: { String(format: "%.1f s", $0) },
            onEditingChanged: editor.editing(label))
    }
}

// MARK: - Speed

private struct SpeedInspector: View {
    let editor: TimelineEditor
    private let presets: [Double] = [0.25, 0.5, 1, 2, 4]

    var body: some View {
        let clips = editor.selectedClips.filter(\.content.usesSourceTime)
        if let first = clips.first {
            InspectorSection("Speed") {
                HStack(spacing: 4) {
                    ForEach(presets, id: \.self) { s in
                        Button("\(TimelineCanvas.speed(Rational(approximating: s)))×") { editor.setSpeed(Rational(approximating: s)) }
                            .buttonStyle(.hero(.tertiary, size: .sm, isSelected: first.retime.constantSpeed == Rational(approximating: s)))
                    }
                }
                Toggle(
                    "Keep pitch",
                    isOn: editor.binding(
                        "Keep Pitch", default: true, get: { $0.retime.preservesPitch }, set: { $0.retime.preservesPitch = $1 })
                )
                .toggleStyle(.hero)
                Toggle("Play backward", isOn: Binding(get: { first.retime.reversed }, set: { _ in editor.reverse() }))
                    .toggleStyle(.hero)
                Button("Freeze Frame at Playhead", systemImage: "pause.rectangle") { editor.freezeFrame() }
                    .buttonStyle(.hero(.tertiary, size: .sm))
                note("Changing speed changes the clip’s length; later clips move to make room.")
            }
        } else {
            note("Select a video or sound clip to change its speed.")
        }
    }
}

// MARK: - Titles

private struct TextInspector: View {
    let editor: TimelineEditor

    var body: some View {
        if let clip = editor.inspectedClip, case .title(let title) = clip.content {
            InspectorSection("Text") {
                TitleField(text: title.text) { text in edit("Edit Title") { $0.text = text } }
                    .id(clip.id)
            }
            InspectorSection("Style") {
                InspectorSlider(
                    label: "Size", value: titleBinding("Text Size", \.style.size, title), range: 0.02...0.3, step: 0.005,
                    format: { "\(Int(($0 * 100).rounded())) %" }, onEditingChanged: editor.editing("Text Size"))
                Picker("Font", selection: titleBinding("Text Font", \.style.fontName, title)) {
                    Text("System").tag(String?.none)
                    ForEach(NSFontManager.shared.availableFontFamilies, id: \.self) { Text($0).tag(Optional($0)) }
                }
                Picker("Weight", selection: titleBinding("Text Weight", \.style.weight, title)) {
                    ForEach(TextStyle.Weight.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                Picker("Align", selection: titleBinding("Text Alignment", \.style.alignment, title)) {
                    Image(systemName: "text.alignleft").tag(TextStyle.Alignment.leading)
                    Image(systemName: "text.aligncenter").tag(TextStyle.Alignment.center)
                    Image(systemName: "text.alignright").tag(TextStyle.Alignment.trailing)
                }
                .pickerStyle(.segmented)
                InspectorSlider(
                    label: "Tracking", value: titleBinding("Text Tracking", \.style.letterSpacing, title), range: -0.1...0.5,
                    format: { String(format: "%+.2f", $0) }, onEditingChanged: editor.editing("Text Tracking"))
                InspectorSlider(
                    label: "Line spacing", value: titleBinding("Text Line Spacing", \.style.lineSpacing, title), range: -0.2...1,
                    format: { String(format: "%+.2f", $0) }, onEditingChanged: editor.editing("Text Line Spacing"))
                ColorSwatches(
                    selection: Binding(get: { title.style.color.color }, set: { c in edit("Text Color") { $0.style.color = RGBA(c) } }))
                Toggle(
                    "Gradient fill",
                    isOn: Binding(
                        get: { title.style.gradient != nil },
                        set: { on in
                            edit("Text Gradient") { t in
                                t.style.gradient = on ? TextGradient(from: t.style.color, to: TextGradient().to, angle: 90) : nil
                            }
                        })
                )
                .toggleStyle(.hero)
                if let gradient = title.style.gradient {
                    HStack {
                        ColorPicker(
                            "From",
                            selection: Binding(
                                get: { gradient.from.color }, set: { c in edit("Text Gradient") { $0.style.gradient?.from = RGBA(c) } }))
                        ColorPicker(
                            "To",
                            selection: Binding(
                                get: { gradient.to.color }, set: { c in edit("Text Gradient") { $0.style.gradient?.to = RGBA(c) } }))
                    }
                    .font(.system(size: 12))
                    InspectorSlider(
                        label: "Gradient angle",
                        value: Binding(get: { gradient.angle }, set: { a in edit("Text Gradient") { $0.style.gradient?.angle = a } }),
                        range: 0...360, step: 1, format: { "\(Int($0.rounded()))°" }, onEditingChanged: editor.editing("Text Gradient"))
                }
                Toggle(
                    "Background box",
                    isOn: Binding(get: { title.style.box != nil }, set: { on in edit("Text Box") { $0.style.box = on ? TextBox() : nil } })
                )
                .toggleStyle(.hero)
                Toggle(
                    "Shadow",
                    isOn: Binding(
                        get: { title.style.shadow != nil }, set: { on in edit("Text Shadow") { $0.style.shadow = on ? TextShadow() : nil } }
                    )
                )
                .toggleStyle(.hero)
                Toggle(
                    "Outline",
                    isOn: Binding(
                        get: { title.style.stroke != nil },
                        set: { on in edit("Text Outline") { $0.style.stroke = on ? TextStroke() : nil } })
                )
                .toggleStyle(.hero)
            }
            InspectorSection("Animation") {
                Picker("In", selection: titleBinding("Title Animation", \.animationIn, title)) {
                    ForEach(TitleAnimation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Out", selection: titleBinding("Title Animation", \.animationOut, title)) {
                    ForEach(TitleAnimation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                InspectorSlider(
                    label: "Length",
                    value: Binding(
                        get: { title.animationDuration.seconds },
                        set: { v in edit("Animation Length") { $0.animationDuration = editor.rate.snap(Time(seconds: v)) } }),
                    range: 0.1...2, step: 0.05, format: { String(format: "%.2f s", $0) },
                    onEditingChanged: editor.editing("Animation Length"))
            }
            InspectorSection("Placement") {
                HStack {
                    ForEach(TextPlacement.allCases, id: \.self) { place in
                        Button(place.title) {
                            editor.updateClips("Place Text", [clip.id]) { c in
                                c.transform.position.setConstant(Vec2(x: c.transform.position.value.x, y: place.offset))
                            }
                        }
                    }
                }
                .buttonStyle(.hero(.tertiary, size: .sm))
            }
        } else {
            note("Select a title to style it, or add one at the playhead.")
            Button("Add Title", systemImage: "textformat") { editor.addTitle() }
                .buttonStyle(.hero(.secondary, size: .sm))
        }
    }

    private func edit(_ name: String, _ change: @escaping (inout Title) -> Void) {
        guard let id = editor.inspectedClip?.id else { return }
        editor.updateClips(name, [id]) { clip in
            guard case .title(var t) = clip.content else { return }
            change(&t)
            clip.content = .title(t)
        }
    }

    private func titleBinding<V>(_ name: String, _ path: WritableKeyPath<Title, V>, _ title: Title) -> Binding<V> {
        Binding(get: { title[keyPath: path] }, set: { v in edit(name) { $0[keyPath: path] = v } })
    }
}

/// Edits a draft and commits on Return or when focus leaves, so typing isn’t one undo step per key.
private struct TitleField: View {
    let text: String
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Title text", text: $draft, axis: .vertical)
            .textFieldStyle(.hero)
            .lineLimit(1...4)
            .focused($focused)
            .onSubmit { if draft != text { commit(draft) } }
            .onChange(of: focused) { if focused == false, draft != text { commit(draft) } }
            .onAppear { draft = text }
    }
}

/// Where a title sits vertically; the same offsets the `placement` op key uses.
private enum TextPlacement: CaseIterable {
    case top, upperThird, center, lowerThird, bottom
    var title: String {
        switch self {
        case .top: "Top"
        case .upperThird: "Upper"
        case .center: "Middle"
        case .lowerThird: "Lower"
        case .bottom: "Bottom"
        }
    }
    var offset: Double {
        switch self {
        case .top: -0.38
        case .upperThird: -0.28
        case .center: 0
        case .lowerThird: 0.28
        case .bottom: 0.38
        }
    }
}

extension TitleAnimation {
    var title: String {
        switch self {
        case .none: "None"
        case .fade: "Fade"
        case .slideUp: "Slide Up"
        case .slideDown: "Slide Down"
        case .scale: "Scale"
        case .typewriter: "Typewriter"
        case .wordByWord: "Word by Word"
        case .pop: "Pop"
        case .blurIn: "Blur In"
        case .slideLeft: "Slide Left"
        case .slideRight: "Slide Right"
        }
    }
}

// MARK: - Captions

private struct CaptionsInspector: View {
    let editor: TimelineEditor

    var body: some View {
        if let track = editor.project.captions.first {
            InspectorSection("Captions") {
                Toggle("Show", isOn: editor.captionBinding("Show Captions", \.isEnabled, default: true)).toggleStyle(.hero)
                Toggle("Burn into the picture", isOn: editor.captionBinding("Burn In Captions", \.burnIn, default: true)).toggleStyle(.hero)
                Picker("Position", selection: editor.captionBinding("Caption Position", \.style.placement, default: .bottom)) {
                    Text("Bottom").tag(CaptionStyle.Placement.bottom)
                    Text("Top").tag(CaptionStyle.Placement.top)
                }
                .pickerStyle(.segmented)
                Picker(
                    "Look",
                    selection: Binding(
                        get: { track.style.preset.flatMap(CaptionPreset.init(rawValue:)) },
                        set: { preset in if let preset { editor.applyCaptionPreset(preset) } })
                ) {
                    if track.style.preset.flatMap(CaptionPreset.init(rawValue:)) == nil { Text("Custom").tag(CaptionPreset?.none) }
                    ForEach(CaptionPreset.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                InspectorSlider(
                    label: "Size", value: editor.captionBinding("Caption Size", \.style.text.size, default: 0.05), range: 0.02...0.12,
                    step: 0.005,
                    format: { "\(Int(($0 * 100).rounded())) %" })
                Toggle(
                    "Highlight the spoken word",
                    isOn: Binding(
                        get: { track.style.highlight != nil },
                        set: { on in
                            editor.perform("Caption Highlight") {
                                $0.captions[0].style.highlight = on ? RGBA(red: 1, green: 0.84, blue: 0.2) : nil
                            }
                        })
                )
                .toggleStyle(.hero)
                Toggle(
                    "Keep spoken words lit",
                    isOn: Binding(
                        get: { track.style.highlightSpoken == true },
                        set: { on in editor.perform("Caption Highlight") { $0.captions[0].style.highlightSpoken = on ? true : nil } })
                )
                .toggleStyle(.hero)
                .disabled(track.style.highlight == nil)
            }
            InspectorSection("Files") {
                HStack {
                    Button("Import…") { editor.importCaptions() }.help("Add cues from an SRT, VTT or ASS file")
                    Button("Save SRT…") { editor.saveCaptions(vtt: false) }
                    Button("Save VTT…") { editor.saveCaptions(vtt: true) }
                    Button("Redo") { editor.autoCaptions() }.help("Transcribe again and replace the automatic captions")
                }
                .buttonStyle(.hero(.tertiary, size: .sm))
            }
            InspectorSection("Cues") {
                let cues = editor.project.resolvedCues(track)
                if cues.isEmpty { note("No captions on the timeline yet.") }
                ForEach(cues, id: \.cueID) { cue in
                    CueRow(editor: editor, cue: cue)
                }
            }
        } else {
            note("Folio listens to the timeline on this Mac and writes captions with word timings. Nothing leaves your Mac.")
            Button("Auto Captions", systemImage: "captions.bubble") { editor.autoCaptions() }
                .buttonStyle(.hero(.primary, size: .sm))
            Button("Import SRT, VTT or ASS…") { editor.importCaptions() }
                .buttonStyle(.hero(.tertiary, size: .sm))
        }
    }
}

private struct CueRow: View {
    let editor: TimelineEditor
    let cue: ResolvedCue
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(Timecode.string(cue.range.start, rate: editor.rate)) { editor.seek(to: cue.range.start) }
                .buttonStyle(.plain).font(.system(size: 11).monospacedDigit()).foregroundStyle(Hero.accentSoftForeground)
            TextField("Caption", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .onSubmit { if draft != cue.text { editor.setCueText(cue.cueID, draft) } }
        }
        .onAppear { draft = cue.text }
        .onChange(of: cue.text) { draft = cue.text }
    }
}
