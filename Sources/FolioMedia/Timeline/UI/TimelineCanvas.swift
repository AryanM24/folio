import AppKit
import FolioKit
import SwiftUI

/// The timeline in SwiftUI: an `NSScrollView` around the AppKit canvas. SwiftUI diffing
/// thousands of clips during a drag is too slow, so the canvas draws itself.
struct TimelinePanel: NSViewRepresentable {
    let editor: TimelineEditor

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.horizontalScrollElasticity = .none
        let canvas = TimelineCanvas(editor: editor)
        scroll.documentView = canvas
        scroll.contentView.postsBoundsChangedNotifications = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let canvas = scroll.documentView as? TimelineCanvas else { return }
        // Reading these here subscribes this view to them, so any change redraws.
        _ = (
            editor.project, editor.selection, editor.playhead, editor.scale, editor.tool, editor.thumbnails, editor.peaks, editor.missing,
            editor.rangeSelection
        )
        canvas.refresh()
    }
}

/// Draws the ruler, track headers, clips (with filmstrips and waveforms), caption cues,
/// markers and the playhead, and turns the mouse and keys into edits.
final class TimelineCanvas: NSView {
    private let editor: TimelineEditor
    var editorRef: TimelineEditor { editor }
    private var lanes: [Lane] = []
    private var drag: DragState?
    /// Where a drag snapped, drawn as a guide.
    private var snapGuide: Time?
    /// Where a shift-drag on the ruler began: it sets the editor's range.
    private var rangeAnchor: Time?

    private struct DragState {
        var start: CGPoint
        var edit: DragEdit?
        var base: Project
        var startTrack: Int?
        var began = false
    }

    init(editor: TimelineEditor) {
        self.editor = editor
        super.init(frame: CGRect(x: 0, y: 0, width: 1200, height: 240))
        setAccessibilityRole(.group)
        setAccessibilityLabel("Timeline")
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        editor.window = window
        window?.makeFirstResponder(self)
        if let clip = enclosingScrollView?.contentView {
            NotificationCenter.default.addObserver(
                self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    @objc private func scrolled() { needsDisplay = true }

    private var header: CGFloat { TimelineMetrics.headerWidth }
    private var project: Project { editor.project }
    private var scale: TimelineScale { editor.scale }

    /// Resizes to the project and redraws; during playback keeps the playhead in view.
    func refresh() {
        lanes = TimelineLayout.lanes(for: project)
        let visible = enclosingScrollView?.contentView.bounds.size ?? bounds.size
        editor.visibleWidth = visible.width
        let width = max(visible.width, header + scale.x(project.duration) + 320)
        let height = max(visible.height, TimelineLayout.height(of: lanes))
        if frame.size != CGSize(width: width, height: height) { setFrameSize(CGSize(width: width, height: height)) }
        if editor.isPlaying {
            let x = header + scale.x(editor.playhead)
            let shown = visibleRect
            if x < shown.minX + header || x > shown.maxX - 40 { scroll(CGPoint(x: max(0, x - header - 40), y: shown.minY)) }
        }
        needsDisplay = true
        setAccessibilityChildren(nil)
    }

    /// The lanes-area point (x = 0 is time zero) for a view point.
    private func lanePoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x - header, y: p.y - visibleRect.minY < TimelineMetrics.rulerHeight ? p.y - visibleRect.minY : p.y)
    }

    private func time(at p: CGPoint) -> Time { scale.time(atX: p.x - header, rate: project.frameRate) }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor(Hero.background).setFill()
        dirtyRect.fill()
        let shown = visibleRect
        for lane in lanes {
            NSColor(Hero.backgroundSecondary).setFill()
            CGRect(x: shown.minX, y: lane.y, width: shown.width, height: lane.height).fill()
            switch lane.content {
            case .track(let t): drawClips(of: t, in: lane, visible: shown)
            case .captions(let c): drawCues(of: c, in: lane, visible: shown)
            }
        }
        if let snapGuide {
            NSColor(Hero.warning).setFill()
            CGRect(x: header + scale.x(snapGuide) - 0.5, y: shown.minY, width: 1, height: shown.height).fill()
        }
        drawRuler(shown)
        drawPlayhead(shown)
        drawHeaders(shown)
    }

    private func drawClips(of t: Int, in lane: Lane, visible: CGRect) {
        let track = project.tracks[t]
        for clip in track.clips {
            var r = TimelineLayout.rect(of: clip, in: lane, scale: scale).offsetBy(dx: header, dy: 0)
            guard r.maxX >= visible.minX + header, r.minX <= visible.maxX else { continue }
            r = r.insetBy(dx: 0.5, dy: 1)
            let shape = NSBezierPath(roundedRect: r, xRadius: Hero.Radius.md, yRadius: Hero.Radius.md)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            let source = clip.sourceID.flatMap(project.source)
            let missing = source.map { editor.missing.contains($0.id) } ?? false
            fill(for: clip, on: track).setFill()
            r.fill()
            if missing == false, let source {
                if track.kind == .audio || source.kind == .audio {
                    drawWaveform(clip, source, in: r)
                } else {
                    drawFilmstrip(clip, source, in: r)
                }
            }
            if clip.transitionIn != nil { drawTransitionMark(at: r.minX, in: r) }
            if clip.transitionOut != nil { drawTransitionMark(at: r.maxX - 12, in: r) }
            drawLabel(for: clip, source: source, in: r, missing: missing)
            if clip.isEnabled == false || track.isHidden || (track.kind == .audio && track.isMuted) {
                NSColor(Hero.background).withAlphaComponent(0.55).setFill()
                r.fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            let selected = editor.selection.contains(clip.id)
            (selected ? NSColor(Hero.accent) : NSColor(Hero.border)).setStroke()
            let outline = NSBezierPath(
                roundedRect: r.insetBy(dx: selected ? 1 : 0.5, dy: selected ? 1 : 0.5), xRadius: Hero.Radius.md, yRadius: Hero.Radius.md)
            outline.lineWidth = selected ? 2 : 1
            outline.stroke()
        }
    }

    private func fill(for clip: Clip, on track: Track) -> NSColor {
        switch clip.content {
        case .title: NSColor(Hero.warning).withAlphaComponent(0.28)
        case .color(let c): NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
        case .media, .image, .freeze:
            track.kind == .audio ? NSColor(Hero.success).withAlphaComponent(0.18) : NSColor(Hero.accentSoft)
        }
    }

    /// Frames tiled across the clip, each from the source time under its left edge.
    private func drawFilmstrip(_ clip: Clip, _ source: MediaSource, in r: CGRect) {
        guard let frames = editor.thumbnails[source.id], frames.isEmpty == false else { return }
        let aspect = CGFloat(source.width ?? 16) / CGFloat(max(1, source.height ?? 9))
        let tile = r.height * aspect
        let length = source.duration?.seconds ?? 0
        var x = r.minX
        while x < r.maxX {
            let offset = scale.duration(x - r.minX)
            let at = clip.sourceTime(atOffset: min(offset, clip.duration)) ?? clip.sourceStart
            let i = length > 0 ? min(frames.count - 1, max(0, Int(at.seconds / length * Double(frames.count)))) : 0
            if let image = frames[i] {
                drawImage(image, in: CGRect(x: x, y: r.minY, width: tile, height: r.height))
            }
            x += tile
        }
    }

    /// Core Graphics draws images y-up; the canvas is flipped.
    private func drawImage(_ image: CGImage, in r: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: r.maxY + r.minY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: r)
        ctx.restoreGState()
    }

    /// Peaks under each point of the clip, mirrored around the middle.
    private func drawWaveform(_ clip: Clip, _ source: MediaSource, in r: CGRect) {
        guard let peaks = editor.peaks[source.id], peaks.isEmpty == false, let length = source.duration?.seconds, length > 0 else { return }
        let path = NSBezierPath()
        let mid = r.midY, half = r.height / 2 - 3
        let gain = clip.audio.volume.value
        let lo = max(r.minX, visibleRect.minX + header), hi = min(r.maxX, visibleRect.maxX)
        var x = lo
        while x < hi {
            let offset = scale.duration(x - r.minX)
            let at = clip.sourceTime(atOffset: min(offset, clip.duration)) ?? clip.sourceStart
            let i = min(peaks.count - 1, max(0, Int(at.seconds / length * Double(peaks.count))))
            let h = max(0.5, CGFloat(min(1, Double(peaks[i]) * gain)) * half)
            path.appendRect(CGRect(x: x, y: mid - h, width: 1, height: h * 2))
            x += 2
        }
        NSColor(Hero.success).withAlphaComponent(0.7).setFill()
        path.fill()
    }

    private func drawTransitionMark(at x: CGFloat, in r: CGRect) {
        let mark = NSBezierPath()
        mark.move(to: CGPoint(x: x, y: r.minY))
        mark.line(to: CGPoint(x: x + 12, y: r.maxY))
        mark.line(to: CGPoint(x: x + 12, y: r.minY))
        mark.line(to: CGPoint(x: x, y: r.maxY))
        mark.close()
        NSColor.white.withAlphaComponent(0.35).setFill()
        mark.fill()
    }

    private func drawLabel(for clip: Clip, source: MediaSource?, in r: CGRect, missing: Bool) {
        guard r.width > 24 else { return }
        var name = clip.name ?? source?.name ?? "Clip"
        switch clip.content {
        case .title(let title): name = title.text
        case .color: name = clip.name ?? "Color"
        case .freeze: name = "Freeze · \(name)"
        default: break
        }
        var badges: [String] = []
        if clip.retime.isIdentity == false {
            badges.append(clip.retime.reversed ? "Reversed" : clip.retime.constantSpeed.map { "\(Self.speed($0))×" } ?? "Ramp")
        }
        if clip.effects.isEmpty == false { badges.append("fx") }
        if missing { badges.insert("Missing", at: 0) }
        let text = ([name] + badges).joined(separator: "  ·  ")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: missing ? NSColor(Hero.danger) : NSColor(Hero.foreground),
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let x = max(r.minX + 6, visibleRect.minX + header + 6)
        let box = CGRect(x: x - 4, y: r.minY + 3, width: min(size.width + 8, r.maxX - x - 2), height: size.height + 2)
        guard box.width > 8 else { return }
        NSColor(Hero.surface).withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: box, xRadius: Hero.Radius.sm, yRadius: Hero.Radius.sm).fill()
        (text as NSString).draw(in: box.insetBy(dx: 4, dy: 1), withAttributes: attributes)
    }

    static func speed(_ r: Rational) -> String {
        let v = r.doubleValue
        return v == v.rounded() ? String(Int(v)) : String(format: "%.2g", v)
    }

    private func drawCues(of c: Int, in lane: Lane, visible: CGRect) {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor(Hero.foreground)]
        for cue in project.resolvedCues(project.captions[c]) {
            let r = CGRect(
                x: header + scale.x(cue.range.start), y: lane.y + 1, width: max(2, scale.x(cue.range.end) - scale.x(cue.range.start) - 1),
                height: lane.height - 2)
            guard r.maxX >= visible.minX + header, r.minX <= visible.maxX else { continue }
            NSColor(Hero.default).setFill()
            NSBezierPath(roundedRect: r, xRadius: Hero.Radius.sm, yRadius: Hero.Radius.sm).fill()
            if r.width > 16 {
                let line = cue.text.replacingOccurrences(of: "\n", with: " ")
                (line as NSString).draw(
                    with: r.insetBy(dx: 4, dy: 4), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: attributes)
            }
        }
    }

    private func drawRuler(_ shown: CGRect) {
        let band = CGRect(x: shown.minX, y: shown.minY, width: shown.width, height: TimelineMetrics.rulerHeight)
        NSColor(Hero.surface).setFill()
        band.fill()
        NSColor(Hero.separator).setFill()
        CGRect(x: band.minX, y: band.maxY - 1, width: band.width, height: 1).fill()
        let step = scale.tickStep()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor(Hero.muted),
        ]
        let first = max(0, floor(Double(shown.minX - header) / scale.pointsPerSecond / step) * step)
        var s = first
        while header + CGFloat(s * scale.pointsPerSecond) < shown.maxX {
            let x = header + CGFloat(s * scale.pointsPerSecond)
            NSColor(Hero.border).setFill()
            CGRect(x: x, y: band.maxY - 8, width: 1, height: 7).fill()
            // Minor ticks at quarters.
            for q in 1..<4 {
                CGRect(x: x + CGFloat(step * Double(q) / 4 * scale.pointsPerSecond), y: band.maxY - 4, width: 1, height: 3).fill()
            }
            (Timecode.ruler(s, step: step) as NSString).draw(at: CGPoint(x: x + 3, y: band.minY + 3), withAttributes: attributes)
            s += step
        }
        let bands =
            project.markers.compactMap { m in m.range.map { (m, $0) } }.map { ($0.0, $0.1, Hero.accent) }
            + (editor.rangeSelection.map { [(Marker(time: $0.start), $0, Hero.accentSoftForeground)] } ?? [])
        for (marker, range, color) in bands {
            let x0 = header + scale.x(range.start), x1 = header + scale.x(range.end)
            guard x1 >= shown.minX + header, x0 <= shown.maxX else { continue }
            NSColor(color).withAlphaComponent(marker.name.isEmpty && marker.kind == .standard && marker.color == nil ? 0.35 : 0.25)
                .setFill()
            CGRect(
                x: max(x0, shown.minX + header), y: band.minY + 12, width: max(2, x1 - max(x0, shown.minX + header)),
                height: band.height - 14
            ).fill()
        }
        for marker in project.markers {
            let x = header + scale.x(marker.time)
            guard x >= shown.minX + header - 6, x <= shown.maxX + 6 else { continue }
            let color: Color =
                switch marker.kind {
                case .chapter: Hero.accent
                case .todo: marker.isDone ? Hero.success : Hero.warning
                case .standard: Hero.muted
                }
            let flag = NSBezierPath()
            flag.move(to: CGPoint(x: x - 5, y: band.minY + 12))
            flag.line(to: CGPoint(x: x + 5, y: band.minY + 12))
            flag.line(to: CGPoint(x: x, y: band.maxY - 2))
            flag.close()
            NSColor(color).setFill()
            flag.fill()
        }
    }

    private func drawPlayhead(_ shown: CGRect) {
        let x = header + scale.x(editor.playhead)
        guard x >= shown.minX + header - 1, x <= shown.maxX else { return }
        NSColor(Hero.accent).setFill()
        CGRect(x: x - 0.5, y: shown.minY, width: 1, height: shown.height).fill()
        let knob = NSBezierPath(roundedRect: CGRect(x: x - 5, y: shown.minY + 2, width: 10, height: 12), xRadius: 3, yRadius: 3)
        knob.fill()
    }

    /// Sticky track headers: name plus visibility (or mute) and lock toggles.
    private func drawHeaders(_ shown: CGRect) {
        let column = CGRect(x: shown.minX, y: shown.minY, width: header, height: shown.height)
        NSColor(Hero.surface).setFill()
        column.fill()
        NSColor(Hero.separator).setFill()
        CGRect(x: column.maxX - 1, y: column.minY, width: 1, height: column.height).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor(Hero.foreground),
        ]
        for lane in lanes {
            let name: String
            var icons: [(String, Bool)] = []
            switch lane.content {
            case .track(let t):
                let track = project.tracks[t]
                name = track.name
                icons = headerIcons(track)
            case .captions(let c):
                name = project.captions[c].name == "Captions" ? "CC" : project.captions[c].name
            }
            (name as NSString).draw(at: CGPoint(x: column.minX + 12, y: lane.y + lane.height / 2 - 8), withAttributes: attributes)
            for (i, icon) in icons.enumerated() {
                let r = iconRect(i, lane: lane, column: column)
                let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
                guard let image = NSImage(systemSymbolName: icon.0, accessibilityDescription: nil)?.withSymbolConfiguration(config) else {
                    continue
                }
                let tint = icon.1 ? NSColor(Hero.accent) : NSColor(Hero.muted)
                let tinted = NSImage(size: image.size, flipped: false) { rect in
                    image.draw(in: rect)
                    tint.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(
                    in: CGRect(
                        x: r.midX - image.size.width / 2, y: r.midY - image.size.height / 2, width: image.size.width,
                        height: image.size.height))
            }
        }
        NSColor(Hero.surface).setFill()
        CGRect(x: column.minX, y: column.minY, width: header, height: TimelineMetrics.rulerHeight).fill()
        (Timecode.string(editor.playhead, rate: project.frameRate) as NSString).draw(
            at: CGPoint(x: column.minX + 12, y: column.minY + 5),
            withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor(Hero.accentSoftForeground),
            ])
    }

    /// (symbol, is the non-default state on): hide/mute, then lock.
    private func headerIcons(_ track: Track) -> [(String, Bool)] {
        let first =
            track.kind == .audio
            ? (track.isMuted ? "speaker.slash" : "speaker.wave.2", track.isMuted) : (track.isHidden ? "eye.slash" : "eye", track.isHidden)
        return [first, (track.isLocked ? "lock.fill" : "lock.open", track.isLocked)]
    }

    private func iconRect(_ i: Int, lane: Lane, column: CGRect) -> CGRect {
        CGRect(x: column.maxX - 28 - CGFloat(1 - i) * 24, y: lane.y + lane.height / 2 - 10, width: 20, height: 20)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        if p.x - visibleRect.minX < header {
            if p.y - visibleRect.minY >= TimelineMetrics.rulerHeight { headerClick(p) }
            return
        }
        let hit = TimelineHit.at(lanePoint(p), project: project, lanes: lanes, scale: scale)
        let flags = event.modifierFlags
        switch hit {
        case .clip(let id, _, _):
            if editor.tool == .blade {
                editor.blade(id, at: time(at: p))
                return
            }
            if flags.contains(.shift) || flags.contains(.command) {
                if editor.selection.contains(id) { editor.selection.remove(id) } else { editor.selection.insert(id) }
            } else if editor.selection.contains(id) == false {
                editor.selection = [id]
            }
            if event.clickCount == 2 { editor.seek(to: project.clip(id)?.start ?? editor.playhead) }
        case .marker(let id):
            if let marker = project.markers.first(where: { $0.id == id }) { editor.seek(to: marker.time) }
        case .cue:
            editor.inspectorTab = .captions
            editor.seek(to: time(at: p))
        case .ruler:
            if flags.contains(.shift) {
                rangeAnchor = time(at: p)
                editor.rangeSelection = nil
                return
            }
            editor.seek(to: time(at: p))
        case .empty:
            editor.selection = []
        }
        let edit = DragEdit.decide(
            tool: editor.tool, hit: hit, project: project, selection: editor.selection, option: flags.contains(.option))
        var startTrack: Int?
        if case .clip(_, let t, _) = hit { startTrack = t }
        drag = DragState(start: p, edit: edit, base: project, startTrack: startTrack)
    }

    override func mouseDragged(with event: NSEvent) {
        if let anchor = rangeAnchor {
            autoscroll(with: event)
            editor.setRange(from: anchor, to: time(at: convert(event.locationInWindow, from: nil)))
            needsDisplay = true
            return
        }
        guard var state = drag, let edit = state.edit else { return }
        let p = convert(event.locationInWindow, from: nil)
        autoscroll(with: event)
        if edit == .scrub {
            editor.seek(to: time(at: p))
            return
        }
        guard state.began || abs(p.x - state.start.x) > 2 || abs(p.y - state.start.y) > 4 else { return }
        if state.began == false {
            state.began = true
            editor.store.beginGesture(edit.actionName)
        }
        drag = state
        let rate = project.frameRate
        var delta = rate.snap(scale.duration(p.x - state.start.x))
        snapGuide = nil
        if editor.snapping {
            let targets = Snapping.targets(in: state.base, playhead: editor.playhead, excluding: edit.movingClips(in: state.base))
            let edges = edit.snappingEdges(in: state.base, delta: delta)
            if let adjust = Snapping.adjustment(for: edges, targets: targets, tolerance: scale.duration(TimelineMetrics.snapDistance)) {
                delta = rate.snap(delta + adjust)
                snapGuide = edges.map { $0 + adjust }.first { e in targets.contains(e) }
            }
        }
        var trackDelta = 0
        if case .move = edit, let from = state.startTrack, let lane = lanes.first(where: { $0.range.contains(p.y) }),
            let to = lane.trackIndex,
            project.tracks[to].kind.isVisual == project.tracks[from].kind.isVisual
        {
            trackDelta = to - from
        }
        // An edit the model refuses (a locked track, no room) keeps the last good state.
        if let moved = try? edit.apply(to: state.base, delta: delta, trackDelta: trackDelta) {
            editor.store.edit(edit.actionName) { $0 = moved }
        }
    }

    override func mouseUp(with event: NSEvent) {
        rangeAnchor = nil
        if drag?.began == true { editor.store.endGesture() }
        drag = nil
        snapGuide = nil
        needsDisplay = true
    }

    // MARK: Dropping media

    /// Files from the media bin or Finder: a guide shows where they'll land, and dropping
    /// inserts them there, on the lane under the pointer when it suits them.
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: Self.fileURLsOnly) else { return [] }
        snapGuide = dropTime(sender)
        needsDisplay = true
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        snapGuide = nil
        needsDisplay = true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        snapGuide = nil
        needsDisplay = true
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: Self.fileURLsOnly) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        let track = lanes.first { $0.range.contains(convert(sender.draggingLocation, from: nil).y) }?.trackIndex
        let at = dropTime(sender)
        Task { await editor.drop(urls, at: at, track: track) }
        return true
    }

    private static let fileURLsOnly: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]

    /// The time under the pointer, snapped to clip edges, markers and the playhead when snapping is on.
    private func dropTime(_ sender: any NSDraggingInfo) -> Time {
        let t = time(at: convert(sender.draggingLocation, from: nil))
        guard editor.snapping else { return t }
        let targets = Snapping.targets(in: project, playhead: editor.playhead)
        return Snapping.snap(t, to: targets, tolerance: scale.duration(TimelineMetrics.snapDistance)) ?? t
    }

    private func headerClick(_ p: CGPoint) {
        guard let lane = lanes.first(where: { $0.range.contains(p.y) }), let t = lane.trackIndex else { return }
        let column = CGRect(x: visibleRect.minX, y: visibleRect.minY, width: header, height: visibleRect.height)
        let track = project.tracks[t]
        if iconRect(0, lane: lane, column: column).insetBy(dx: -2, dy: -2).contains(p) {
            if track.kind == .audio {
                editor.toggle(\.isMuted, track: t, name: track.isMuted ? "Unmute Track" : "Mute Track")
            } else {
                editor.toggle(\.isHidden, track: t, name: track.isHidden ? "Show Track" : "Hide Track")
            }
        } else if iconRect(1, lane: lane, column: column).insetBy(dx: -2, dy: -2).contains(p) {
            editor.toggle(\.isLocked, track: t, name: track.isLocked ? "Unlock Track" : "Lock Track")
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        if p.x - visibleRect.minX < header {
            guard p.y - visibleRect.minY >= TimelineMetrics.rulerHeight, let lane = lanes.first(where: { $0.range.contains(p.y) }),
                let t = lane.trackIndex
            else { return nil }
            let track = project.tracks[t]
            menu.addItem(item("Rename…") { $0.promptRename(track: track.id) })
            menu.addItem(
                item(track.kind == .audio ? (track.isMuted ? "Unmute" : "Mute") : (track.isHidden ? "Show" : "Hide")) {
                    $0.toggle(track.kind == .audio ? \.isMuted : \.isHidden, track: t, name: "Change Track")
                })
            menu.addItem(item(track.isLocked ? "Unlock" : "Lock") { $0.toggle(\.isLocked, track: t, name: "Change Track") })
            menu.addItem(
                item(track.isSyncLocked ? "Turn Sync Lock Off" : "Turn Sync Lock On") {
                    $0.toggle(\.isSyncLocked, track: t, name: "Change Track")
                })
            if t > 0 {
                menu.addItem(.separator())
                if t > 1 { menu.addItem(item("Move Down") { $0.moveTrack(track.id, by: -1) }) }
                if t < project.tracks.count - 1 { menu.addItem(item("Move Up") { $0.moveTrack(track.id, by: 1) }) }
                menu.addItem(item("Remove Track") { $0.removeTrack(track.id) })
            }
            return menu
        }
        switch TimelineHit.at(lanePoint(p), project: project, lanes: lanes, scale: scale) {
        case .clip(let id, _, _):
            if editor.selection.contains(id) == false { editor.selection = [id] }
            menu.addItem(item("Split at Playhead") { $0.splitAtPlayhead() })
            menu.addItem(item("Detach Audio") { $0.detachAudio() })
            menu.addItem(item("Duplicate") { $0.duplicateSelection() })
            menu.addItem(.separator())
            menu.addItem(item("Add Cross Dissolve") { $0.addTransition(.dissolve) })
            menu.addItem(item("Link Clips") { $0.linkSelection() })
            menu.addItem(item("Unlink Clips") { $0.unlinkSelection() })
            menu.addItem(.separator())
            menu.addItem(item("Delete") { $0.rippleDelete() })
        case .marker(let id):
            menu.addItem(item("Delete Marker") { $0.removeMarker(id) })
        default:
            menu.addItem(item("Add Marker") { $0.addMarker() })
            if editor.rangeSelection != nil {
                menu.addItem(item("Add Range Marker") { $0.addRangeMarker() })
                menu.addItem(item("Add Range to Agent Chat") { $0.addRangeToChat() })
            }
            menu.addItem(item("Add Title") { $0.addTitle() })
            menu.addItem(item("Add Video Track") { $0.addTrack(.video) })
            menu.addItem(item("Add Audio Track") { $0.addTrack(.audio) })
        }
        return menu
    }

    private func item(_ title: String, _ action: @escaping (TimelineEditor) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(runMenuItem(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = MenuAction(action)
        return item
    }

    @objc private func runMenuItem(_ sender: NSMenuItem) { (sender.representedObject as? MenuAction)?.run(editor) }

    // MARK: Keys, zoom, cursor

    override func keyDown(with event: NSEvent) {
        guard
            let key = TimelineKey.action(
                characters: event.charactersIgnoringModifiers ?? "", keyCode: event.keyCode, modifiers: event.modifierFlags)
        else { return super.keyDown(with: event) }
        switch key {
        case .player(let k): editor.handle(k)
        case .tool(let t): editor.tool = t
        case .toggleSnapping: editor.snapping.toggle()
        case .addMarker: editor.addMarker()
        case .rippleDelete: editor.rippleDelete()
        case .lift: editor.lift()
        case .selectClip(let next): editor.selectClip(next: next)
        case .deselect:
            if drag?.began == true {
                editor.store.cancelGesture()
                drag = nil
                snapGuide = nil
            } else {
                editor.selection = []
            }
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) else { return super.scrollWheel(with: event) }
        zoom(by: pow(1.01, event.scrollingDeltaY), around: convert(event.locationInWindow, from: nil))
    }

    /// Zooms keeping the time under `point` still.
    func zoom(by factor: Double, around point: CGPoint) {
        let anchor = Double(point.x - header) / scale.pointsPerSecond
        let offset = point.x - visibleRect.minX
        editor.scale = scale.zoomed(by: factor)
        refresh()
        scroll(CGPoint(x: max(0, header + CGFloat(anchor * scale.pointsPerSecond) - offset), y: visibleRect.minY))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard p.x - visibleRect.minX >= header else { return NSCursor.arrow.set() }
        switch TimelineHit.at(lanePoint(p), project: project, lanes: lanes, scale: scale) {
        case .clip(_, _, let zone):
            if editor.tool == .blade {
                NSCursor.crosshair.set()
            } else if zone == .body {
                (editor.tool == .trim ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
            } else {
                NSCursor.resizeLeftRight.set()
            }
        default: NSCursor.arrow.set()
        }
    }

    // MARK: Accessibility

    /// Every clip is an element: “Clip 3, Interview.mov, 0:12 to 0:31, track V1”.
    override func accessibilityChildren() -> [Any]? {
        var elements: [Any] = []
        for lane in lanes {
            guard let t = lane.trackIndex else { continue }
            let track = project.tracks[t]
            for (i, clip) in track.clips.enumerated() {
                let r = TimelineLayout.rect(of: clip, in: lane, scale: scale).offsetBy(dx: header, dy: 0)
                let name = clip.name ?? clip.sourceID.flatMap(project.source)?.name ?? "Clip"
                let label =
                    "Clip \(i + 1), \(name), \(Timecode.ruler(clip.start.seconds, step: 1)) to \(Timecode.ruler(clip.end.seconds, step: 1)), track \(track.name)"
                let element = NSAccessibilityElement.element(
                    withRole: .button, frame: NSAccessibility.screenRect(fromView: self, rect: r), label: label, parent: self)
                if let element = element as? NSAccessibilityElement {
                    element.setAccessibilitySelected(editor.selection.contains(clip.id))
                }
                elements.append(element)
            }
        }
        return elements
    }
}

/// What a context-menu item does, carried in `representedObject`.
private final class MenuAction: NSObject {
    let run: (TimelineEditor) -> Void
    init(_ run: @escaping (TimelineEditor) -> Void) { self.run = run }
}

// The Edit menu’s Copy, Cut, Paste and Select All reach the timeline through the responder chain.
extension TimelineCanvas {
    @objc func copy(_ sender: Any?) { editorRef.copySelection() }
    @objc func cut(_ sender: Any?) { editorRef.cutSelection() }
    @objc func paste(_ sender: Any?) { editorRef.paste() }
    @objc override func selectAll(_ sender: Any?) { editorRef.selectAll() }
}
