import AVFoundation
import FolioKit
import SwiftUI

// Editor controls for the colour and mask features: the hue curves, stylised effects, masks,
// colour matching and the scopes panel under the viewer. The same edits the agent ops make.

extension TimelineEditor {
    // MARK: Grade

    var inspectedGrade: Grade {
        for case .grade(let g)? in inspectedClip?.effects.map(\.kind) ?? [] { return g }
        return Grade()
    }

    /// Changes the clip's grade, adding one if it has none.
    func changeGrade(_ name: String, _ change: @escaping (inout Grade) -> Void) {
        guard let id = inspectedClip?.id else { return NSSound.beep() }
        updateClips(name, [id]) { clip in
            if let i = clip.effects.firstIndex(where: { if case .grade = $0.kind { true } else { false } }),
                case .grade(var g) = clip.effects[i].kind
            {
                change(&g)
                clip.effects[i].kind = .grade(g)
            } else {
                var g = Grade()
                change(&g)
                clip.effects.append(Effect(.grade(g)))
            }
        }
    }

    func hueCurvePoints(_ path: WritableKeyPath<HueCurves, [CurvePoint]>) -> [CurvePoint] {
        inspectedGrade.hueCurves?[keyPath: path] ?? []
    }

    func setHueCurve(_ path: WritableKeyPath<HueCurves, [CurvePoint]>, _ points: [CurvePoint]) {
        changeGrade("Hue Curve") { g in
            var curves = g.hueCurves ?? HueCurves()
            curves[keyPath: path] = points
            g.hueCurves = curves.isNeutral ? nil : curves
        }
    }

    // MARK: Stylised effects

    func changeStyle(_ id: EffectID, _ name: String, _ change: @escaping (inout StyleEffect) -> Void) {
        guard let clip = inspectedClip?.id else { return }
        updateClips(name, [clip]) { c in
            guard let i = c.effects.firstIndex(where: { $0.id == id }), case .stylize(var s) = c.effects[i].kind else { return }
            change(&s)
            c.effects[i].kind = .stylize(s)
        }
    }

    /// Limits an effect to a mask (or lifts the limit).
    func toggleEffectMask(_ effect: EffectID, _ mask: MaskID) {
        guard let clip = inspectedClip?.id else { return }
        updateClips("Limit Effect to Mask", [clip]) { c in
            guard let i = c.effects.firstIndex(where: { $0.id == effect }) else { return }
            var ids = c.effects[i].maskIDs ?? []
            if let at = ids.firstIndex(of: mask) { ids.remove(at: at) } else { ids.append(mask) }
            c.effects[i].maskIDs = ids.isEmpty ? nil : ids
            // A mask that limits effects shouldn't also cut the picture.
            if let m = c.masks?.firstIndex(where: { $0.id == mask }), ids.contains(mask) { c.masks?[m].target = .effects }
        }
    }

    // MARK: Masks

    func addMask(_ kind: ClipMask.Kind) {
        guard let id = inspectedClip?.id, (inspectedClip?.masks?.count ?? 0) < VideoOps.maxMasksPerClip else { return NSSound.beep() }
        var mask = ClipMask()
        mask.kind = kind
        if kind == .polygon {
            mask.points = (0..<6).map { i in
                let a = Double(i) / 6 * 2 * .pi
                return Vec2(x: 0.5 + 0.5 * cos(a), y: 0.5 + 0.5 * sin(a))
            }
        }
        updateClips("Add Mask", [id]) { $0.masks = ($0.masks ?? []) + [mask] }
    }

    func changeMask(_ id: MaskID, _ name: String, _ change: @escaping (inout ClipMask, Time) -> Void) {
        guard let clip = inspectedClip?.id else { return }
        updateClips(name, [clip]) { c in
            guard let i = c.masks?.firstIndex(where: { $0.id == id }) else { return }
            change(&c.masks![i], self.offset(in: c))
        }
    }

    func removeMask(_ id: MaskID) {
        guard let clip = inspectedClip?.id else { return }
        updateClips("Remove Mask", [clip]) { c in
            c.masks?.removeAll { $0.id == id }
            if c.masks?.isEmpty == true { c.masks = nil }
            for e in c.effects.indices {
                c.effects[e].maskIDs?.removeAll { $0 == id }
                if c.effects[e].maskIDs?.isEmpty == true { c.effects[e].maskIDs = nil }
            }
        }
    }

    /// Follows the object in the mask's box, from the playhead to the end of the clip.
    func trackMask(_ id: MaskID) {
        guard let clip = inspectedClip, case .media(let sourceID) = clip.content, let source = project.source(sourceID),
            let url = readableURL(source), let mask = clip.masks?.first(where: { $0.id == id })
        else { return NSSound.beep() }
        let offset = self.offset(in: clip)
        guard let start = clip.sourceTime(atOffset: offset) else { return NSSound.beep() }
        let end = clip.sourceRange.end > start ? clip.sourceRange.end : start + Time(seconds: 1)
        let box = mask.rect.value(at: offset)
        runActivity("Tracking") { _ in
            let found = try await ObjectTracker.track(url, from: box, at: start, until: end)
            guard let keys = ObjectTracker.keyframes(found.samples, in: clip) else {
                return self.report(FolioError("The object couldn’t be followed."), title: "Nothing to track")
            }
            self.changeMask(id, "Track Mask") { m, _ in
                m.rect = keys
                m.isTracked = true
            }
            if found.lostAt != nil {
                self.report(FolioError("The mask stays where the object was last seen."), title: "Lost the object")
            }
        }
    }

    // MARK: Colour matching

    /// Grades the inspected clip so a frame of it looks like a frame of `reference`.
    func matchColor(to reference: ClipID, method: ColorMatch.Method, strength: Double) {
        guard let target = inspectedClip, let ref = project.clip(reference), ref.id != target.id else { return NSSound.beep() }
        let p = project
        runActivity("Matching color") { _ in
            let middle = { (c: Clip) in c.start + Time(seconds: c.duration.seconds / 2) }
            let refFrame = try await ClipFrame.render(p, clip: ref.id, at: middle(ref), maxDimension: 480)
            let targetFrame = try await ClipFrame.render(p, clip: target.id, at: middle(target), without: ["grade"], maxDimension: 480)
            let reference = ColorScopes(refFrame), current = ColorScopes(targetFrame)
            self.changeGrade("Match Color") { g in
                g = ColorMatch.correction(target: current, reference: reference, method: method, strength: strength, into: g)
            }
        }
    }

    /// Other clips with a picture, for "Match to…".
    var matchCandidates: [Clip] {
        let me = inspectedClip?.id
        return project.tracks.filter(\.kind.isVisual).flatMap(\.clips).filter { $0.id != me && $0.content.usesSourceTime }
    }

    func clipLabel(_ clip: Clip) -> String {
        "\(clip.name ?? clip.sourceID.flatMap(project.source)?.name ?? "Clip") · \(Timecode.string(clip.start, rate: rate))"
    }
}

// MARK: - Hue curves

/// Four curves in one editor: drag a point, click an empty spot to add one, drag a point off
/// the top or bottom to remove it. The middle line is "no change".
struct HueCurveSection: View {
    let editor: TimelineEditor
    @State private var which = Curve.hueVsHue

    enum Curve: String, CaseIterable {
        case hueVsHue = "Hue vs Hue", hueVsSat = "Hue vs Sat", hueVsLum = "Hue vs Lum", lumVsSat = "Lum vs Sat"

        var path: WritableKeyPath<HueCurves, [CurvePoint]> {
            switch self {
            case .hueVsHue: \.hueVsHue
            case .hueVsSat: \.hueVsSat
            case .hueVsLum: \.hueVsLum
            case .lumVsSat: \.lumVsSat
            }
        }
        var wraps: Bool { self != .lumVsSat }
    }

    var body: some View {
        InspectorSection("Hue Curves") {
            Picker("Curve", selection: $which) {
                ForEach(Curve.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            HueCurveEditor(editor: editor, curve: which)
                .frame(height: 110)
                .id(which)
            HStack {
                Text(which.wraps ? "Hue runs red to red across." : "Brightness runs dark to light across.")
                    .font(.system(size: 11)).foregroundStyle(Hero.muted)
                Spacer()
                Button("Reset") { editor.setHueCurve(which.path, []) }
                    .buttonStyle(.hero(.tertiary, size: .sm))
                    .disabled(editor.hueCurvePoints(which.path).isEmpty)
            }
        }
    }
}

private struct HueCurveEditor: View {
    let editor: TimelineEditor
    let curve: HueCurveSection.Curve
    @State private var dragging: Int?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let points = editor.hueCurvePoints(curve.path)
            ZStack {
                strip.clipShape(.rect(cornerRadius: 6)).opacity(0.35)
                Canvas { context, size in
                    var mid = Path()
                    mid.move(to: CGPoint(x: 0, y: size.height / 2))
                    mid.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                    context.stroke(mid, with: .color(.white.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    var line = Path()
                    let response = ResponseCurve(points, periodic: curve.wraps)
                    for step in 0...120 {
                        let x = Double(step) / 120
                        let y = response?.value(x) ?? 0.5
                        let p = CGPoint(x: x * size.width, y: (1 - y) * size.height)
                        step == 0 ? line.move(to: p) : line.addLine(to: p)
                    }
                    context.stroke(line, with: .color(.white), lineWidth: 1.5)
                    for point in points {
                        let c = CGPoint(x: point.x * size.width, y: (1 - point.y) * size.height)
                        context.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(.white))
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Hero.border))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in drag(value.location, in: size, start: value.startLocation) }
                    .onEnded { value in finish(value.location, in: size) }
            )
        }
        .accessibilityLabel("\(curve.rawValue) curve")
    }

    @ViewBuilder private var strip: some View {
        if curve.wraps {
            LinearGradient(
                colors: (0...12).map { Color(hue: Double($0) / 12, saturation: 0.9, brightness: 0.9) }, startPoint: .leading,
                endPoint: .trailing)
        } else {
            LinearGradient(colors: [.black, .white], startPoint: .leading, endPoint: .trailing)
        }
    }

    private func normalized(_ p: CGPoint, in size: CGSize) -> CurvePoint {
        let x: Double = p.x / max(1, size.width)
        let y: Double = 1 - p.y / max(1, size.height)
        return CurvePoint(x: min(1, max(0, x)), y: y)
    }

    private func drag(_ location: CGPoint, in size: CGSize, start: CGPoint) {
        var points = editor.hueCurvePoints(curve.path)
        if dragging == nil {
            editor.editing("Hue Curve")(true)
            let distance = { (i: Int) -> Double in
                let dx: Double = points[i].x * size.width - start.x
                let dy: Double = (1 - points[i].y) * size.height - start.y
                return hypot(dx, dy)
            }
            let near = points.indices.min { distance($0) < distance($1) }
            if let near, distance(near) < 12 {
                dragging = near
            } else {
                points.append(normalized(start, in: size))
                points.sort { $0.x < $1.x }
                dragging = points.firstIndex { abs($0.x - normalized(start, in: size).x) < 1e-9 }
            }
        }
        guard let i = dragging, points.indices.contains(i) else { return }
        var p = normalized(location, in: size)
        p.y = min(1, max(0, p.y))
        points[i] = p
        points.sort { $0.x < $1.x }
        dragging = points.firstIndex { $0 == p }
        editor.setHueCurve(curve.path, points)
    }

    private func finish(_ location: CGPoint, in size: CGSize) {
        // Dragged clear off the top or bottom: delete the point.
        if let i = dragging, location.y < -24 || location.y > size.height + 24 {
            var points = editor.hueCurvePoints(curve.path)
            if points.indices.contains(i) {
                points.remove(at: i)
                editor.setHueCurve(curve.path, points)
            }
        }
        dragging = nil
        editor.editing("Hue Curve")(false)
    }
}

// MARK: - Stylised effects

extension StyleEffect.Kind {
    /// Control names for `amount`, `size` and `angle`; `nil` hides the control.
    var labels: (amount: String?, size: String?, angle: String?) {
        switch self {
        case .glow: ("Strength", "Radius", nil)
        case .posterize: ("Flatten", nil, nil)
        case .pixelate: (nil, "Block size", nil)
        case .halftone: ("Sharpness", "Dot size", "Angle")
        case .vhs: ("Wear", "Scanlines", nil)
        case .chromaticAberration: ("Fringe", nil, "Direction")
        case .mirror: ("Seam", nil, nil)
        case .invert: ("Mix", nil, nil)
        case .blackAndWhite: ("Mix", nil, nil)
        case .edge: ("Strength", nil, nil)
        case .noiseReduction: ("Noise level", "Keep detail", nil)
        case .lumaKey: ("Cutoff", "Softness", nil)
        }
    }
}

/// An effect in the list: on/off, delete, the mask it's limited to, and its controls.
struct EffectRow: View {
    let editor: TimelineEditor
    let clip: Clip
    let effect: Effect

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(effect.kind.title, isOn: Binding(get: { effect.isEnabled }, set: { editor.setEffectEnabled(effect.id, $0) }))
                    .font(.system(size: 13))
                Spacer()
                if let masks = clip.masks, !masks.isEmpty {
                    Menu {
                        ForEach(Array(masks.enumerated()), id: \.element.id) { n, mask in
                            Toggle(
                                mask.name ?? "Mask \(n + 1)",
                                isOn: Binding(
                                    get: { effect.maskIDs?.contains(mask.id) == true },
                                    set: { _ in editor.toggleEffectMask(effect.id, mask.id) }))
                        }
                    } label: {
                        Image(systemName: effect.maskIDs == nil ? "circle.dashed" : "circle.dashed.inset.filled")
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Limit this effect to a mask")
                    .accessibilityLabel("Limit \(effect.kind.title) to a mask")
                }
                Button {
                    editor.removeEffect(effect.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain).foregroundStyle(Hero.muted)
                .accessibilityLabel("Remove \(effect.kind.title)")
            }
            if case .stylize(let s) = effect.kind { StyleControls(editor: editor, id: effect.id, style: s) }
        }
    }
}

private struct StyleControls: View {
    let editor: TimelineEditor
    let id: EffectID
    let style: StyleEffect

    var body: some View {
        let labels = style.kind.labels
        VStack(alignment: .leading, spacing: 4) {
            if let label = labels.amount { slider(label, \.amount, 0...1) }
            if let label = labels.size { slider(label, \.size, 0...1) }
            if let label = labels.angle { slider(label, \.angle, -180...180, step: 1, format: { "\(Int($0.rounded()))°" }) }
            if !style.kind.options.isEmpty {
                Picker(
                    "Mode",
                    selection: Binding(
                        get: { style.option ?? style.kind.options[0] },
                        set: { value in editor.changeStyle(id, "Change Effect") { $0.option = value } })
                ) {
                    ForEach(style.kind.options, id: \.self) { Text($0.capitalized).tag($0) }
                }
            }
        }
        .padding(.leading, 20)
    }

    private func slider(
        _ label: String, _ path: WritableKeyPath<StyleEffect, Double>, _ range: ClosedRange<Double>, step: Double = 0.01,
        format: @escaping (Double) -> String = { "\(Int(($0 * 100).rounded())) %" }
    ) -> some View {
        InspectorSlider(
            label: label,
            value: Binding(
                get: { style[keyPath: path] }, set: { v in editor.changeStyle(id, "Change \(label)") { $0[keyPath: path] = v } }),
            range: range, step: step, format: format, onEditingChanged: editor.editing("Change \(label)"))
    }
}

// MARK: - Masks

struct MasksSection: View {
    let editor: TimelineEditor
    let clip: Clip

    var body: some View {
        InspectorSection("Masks") {
            ForEach(Array((clip.masks ?? []).enumerated()), id: \.element.id) { n, mask in
                MaskRow(editor: editor, mask: mask, index: n)
            }
            Menu("Add Mask") {
                Button("Rectangle") { editor.addMask(.rectangle) }
                Button("Ellipse") { editor.addMask(.ellipse) }
                Button("Rounded Rectangle") { editor.addMask(.roundedRect) }
                Button("Polygon") { editor.addMask(.polygon) }
                Divider()
                Button("Follow People") { editor.addMask(.person) }
                Button("Follow Subject") { editor.addMask(.subject) }
            }
            .fixedSize()
            note(
                "A mask cuts the picture, or limits effects to its inside: use the dashed circle beside an effect. Track follows an object from the playhead."
            )
        }
    }
}

private struct MaskRow: View {
    let editor: TimelineEditor
    let mask: ClipMask
    let index: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(
                    mask.name ?? "\(mask.kind.title) \(index + 1)",
                    isOn: Binding(
                        get: { mask.isEnabled }, set: { on in editor.changeMask(mask.id, "Mask On or Off") { m, _ in m.isEnabled = on } })
                )
                .font(.system(size: 13))
                if mask.isTracked { Image(systemName: "scope").foregroundStyle(Hero.accentSoftForeground).help("Tracked") }
                Spacer()
                Button {
                    editor.removeMask(mask.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain).foregroundStyle(Hero.muted)
                .accessibilityLabel("Remove mask")
            }
            if !mask.followsSegmentation {
                rect("X", \.x)
                rect("Y", \.y)
                rect("Width", \.width)
                rect("Height", \.height)
            }
            InspectorSlider(
                label: "Feather", value: animated("Mask Feather", \.feather), range: 0...0.1,
                format: { "\(Int(($0 * 1000).rounded()) / 10) %" }, onEditingChanged: editor.editing("Mask Feather"))
            InspectorSlider(
                label: "Opacity", value: animated("Mask Opacity", \.opacity), range: 0...1, format: { "\(Int(($0 * 100).rounded())) %" },
                onEditingChanged: editor.editing("Mask Opacity"))
            HStack {
                Toggle(
                    "Invert",
                    isOn: Binding(get: { mask.invert }, set: { on in editor.changeMask(mask.id, "Invert Mask") { m, _ in m.invert = on } }))
                if mask.kind == .roundedRect || mask.kind == .polygon {
                    Toggle(
                        mask.kind == .polygon ? "Smooth" : "Round",
                        isOn: Binding(
                            get: { mask.kind == .polygon ? mask.smooth : mask.cornerRadius > 0.01 },
                            set: { on in
                                editor.changeMask(mask.id, "Mask Shape") { m, _ in
                                    if m.kind == .polygon { m.smooth = on } else { m.cornerRadius = on ? 0.2 : 0 }
                                }
                            }))
                }
            }
            .font(.system(size: 12))
            HStack {
                Picker(
                    "Cuts",
                    selection: Binding(
                        get: { mask.target }, set: { t in editor.changeMask(mask.id, "Mask Target") { m, _ in m.target = t } })
                ) {
                    Text("Picture").tag(ClipMask.Target.layer)
                    Text("Effects only").tag(ClipMask.Target.effects)
                }
                .font(.system(size: 12))
                if !mask.followsSegmentation {
                    Button("Track", systemImage: "scope") { editor.trackMask(mask.id) }
                        .buttonStyle(.hero(.tertiary, size: .sm))
                        .help("Follow the object in the box from the playhead to the end of the clip")
                }
            }
        }
        .padding(8)
        .background(Hero.background, in: .rect(cornerRadius: 8))
    }

    /// A keyframed number, set at the playhead once animated.
    private func animated(_ name: String, _ path: WritableKeyPath<ClipMask, Keyframed<Double>>) -> Binding<Double> {
        Binding(
            get: { editor.inspectedClip.map { mask[keyPath: path].value(at: editor.offset(in: $0)) } ?? 0 },
            set: { v in
                editor.changeMask(mask.id, name) { m, at in
                    if m[keyPath: path].isAnimated { m[keyPath: path].set(v, at: at) } else { m[keyPath: path].setConstant(v) }
                }
            })
    }

    private func rect(_ label: String, _ edge: WritableKeyPath<Rect, Double>) -> some View {
        let at = editor.inspectedClip.map { editor.offset(in: $0) } ?? .zero
        let hasKey = mask.rect.keys.contains { $0.time == at }
        return InspectorSlider(
            label: label,
            value: Binding(
                get: { mask.rect.value(at: at)[keyPath: edge] },
                set: { v in
                    editor.changeMask(mask.id, "Move Mask") { m, offset in
                        var r = m.rect.value(at: offset)
                        r[keyPath: edge] = v
                        if m.rect.isAnimated { m.rect.set(r, at: offset) } else { m.rect.setConstant(r) }
                        m.isTracked = false
                    }
                }),
            range: edge == \Rect.width || edge == \Rect.height ? 0.02...1 : -0.5...1.5,
            format: { "\(Int(($0 * 100).rounded())) %" },
            keyframe: (
                hasKey,
                {
                    editor.changeMask(mask.id, hasKey ? "Remove Keyframe" : "Add Keyframe") { m, offset in
                        if hasKey { m.rect.removeKey(at: offset) } else { m.rect.set(m.rect.value(at: offset), at: offset) }
                    }
                }
            ), onEditingChanged: editor.editing("Move Mask"))
    }
}

nonisolated extension ClipMask.Kind {
    var title: String {
        switch self {
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .roundedRect: "Rounded"
        case .polygon: "Polygon"
        case .person: "People"
        case .subject: "Subject"
        }
    }
}

// MARK: - Match color

struct MatchColorSection: View {
    let editor: TimelineEditor
    @State private var strength = 1.0
    @State private var method = ColorMatch.Method.stats

    var body: some View {
        let candidates = editor.matchCandidates
        InspectorSection("Match Color") {
            if candidates.isEmpty {
                note("Add another clip to match this one to its look.")
            } else {
                Picker("Method", selection: $method) {
                    Text("Average and spread").tag(ColorMatch.Method.stats)
                    Text("Histogram").tag(ColorMatch.Method.histogram)
                }
                InspectorSlider(label: "Strength", value: $strength, range: 0...1, format: { "\(Int(($0 * 100).rounded())) %" })
                Menu("Match to…") {
                    ForEach(candidates) { c in
                        Button(editor.clipLabel(c)) { editor.matchColor(to: c.id, method: method, strength: strength) }
                    }
                }
                .fixedSize()
            }
        }
    }
}

// MARK: - Scopes

/// Histogram, waveform and vectorscope of the frame under the playhead.
struct ScopesPanel: View {
    let editor: TimelineEditor
    @State private var image: CGImage?

    private struct Key: Equatable {
        var time: Int64
        var revision: Int
    }

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Text("Scopes appear when there is a picture.").font(.system(size: 12)).foregroundStyle(Hero.muted)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 140)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .task(id: key) { await refresh() }
        .accessibilityLabel("Colour scopes")
    }

    /// While playing, redraw about four times a second; paused, on every move.
    private var key: Key {
        let seconds = editor.playhead.seconds
        return Key(time: editor.isPlaying ? Int64(seconds * 4) : Int64((seconds * 1000).rounded()), revision: editor.previewRevision)
    }

    private func refresh() async {
        try? await Task.sleep(for: .milliseconds(editor.isPlaying ? 0 : 120))
        guard !Task.isCancelled, let item = editor.player.currentItem else { return }
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.videoComposition = item.videoComposition
        generator.maximumSize = CGSize(width: 480, height: 480)
        guard let frame = try? await generator.image(at: editor.playhead.cmTime).image, !Task.isCancelled else { return }
        let input = UncheckedSendable(frame)
        let drawn = await Task.detached {
            ColorScopes(input.value).image(size: CGSize(width: 960, height: 320)).map(UncheckedSendable.init)
        }.value
        if !Task.isCancelled, let drawn { image = drawn.value }
    }
}
