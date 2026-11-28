import AppKit

// The timeline view's pure logic: zoom ↔ points, where each lane sits, what's under the
// pointer, snapping, drag edits and the key map. No drawing and no state, so it's unit-tested.

/// Fixed sizes from the design (research §4.6).
nonisolated enum TimelineMetrics {
    static let rulerHeight: CGFloat = 24
    static let headerWidth: CGFloat = 112
    static let videoLane: CGFloat = 44
    static let audioLane: CGFloat = 32
    static let captionLane: CGFloat = 24
    static let laneGap: CGFloat = 2
    /// How close to a clip's edge the pointer must be to grab the edge instead of the body.
    static let edgeZone: CGFloat = 6
    /// Snapping pulls within this many points.
    static let snapDistance: CGFloat = 8
}

/// Zoom: how many points one second takes. Time 0 sits at x = 0 of the lanes area.
nonisolated struct TimelineScale: Equatable, Sendable {
    static let range: ClosedRange<Double> = 4...2400

    var pointsPerSecond: Double

    init(pointsPerSecond: Double = 60) {
        self.pointsPerSecond = min(max(pointsPerSecond, Self.range.lowerBound), Self.range.upperBound)
    }

    func x(_ time: Time) -> CGFloat { CGFloat(time.seconds * pointsPerSecond) }
    /// The time under `x`, never before zero, on the project's frame grid.
    func time(atX x: CGFloat, rate: FrameRate) -> Time { rate.snap(Time(seconds: max(0, Double(x) / pointsPerSecond))) }
    func duration(_ points: CGFloat) -> Time { Time(seconds: Double(points) / pointsPerSecond) }

    func zoomed(by factor: Double) -> TimelineScale { TimelineScale(pointsPerSecond: pointsPerSecond * factor) }

    /// Shows `duration` in `width` points, with a little room after the end.
    static func fitting(_ duration: Time, width: CGFloat) -> TimelineScale {
        let seconds = max(1, duration.seconds * 1.05)
        return TimelineScale(pointsPerSecond: Double(max(100, width)) / seconds)
    }

    /// Ruler ticks: a round step (in seconds) that leaves at least `minSpacing` points between labels.
    func tickStep(minSpacing: CGFloat = 70) -> Double {
        let steps: [Double] = [0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        return steps.first { $0 * pointsPerSecond >= Double(minSpacing) } ?? 3600
    }
}

/// A horizontal band of the timeline.
nonisolated struct Lane: Equatable, Sendable {
    enum Content: Equatable, Sendable {
        case track(Int)
        case captions(Int)
    }
    var content: Content
    var y: CGFloat
    var height: CGFloat

    var range: ClosedRange<CGFloat> { y...(y + height) }
    var trackIndex: Int? { if case .track(let t) = content { t } else { nil } }
}

nonisolated enum TimelineLayout {
    /// Visual tracks top-down with the topmost layer first, then audio tracks in order,
    /// then one lane per caption track: V2, V1, A1, A2, CC.
    static func lanes(for project: Project) -> [Lane] {
        let visual = project.tracks.indices.filter { project.tracks[$0].kind.isVisual }.reversed()
        let audio = project.tracks.indices.filter { project.tracks[$0].kind == .audio }
        var y = TimelineMetrics.rulerHeight + TimelineMetrics.laneGap
        var lanes: [Lane] = []
        for t in Array(visual) + audio {
            let h = project.tracks[t].kind == .audio ? TimelineMetrics.audioLane : TimelineMetrics.videoLane
            lanes.append(Lane(content: .track(t), y: y, height: h))
            y += h + TimelineMetrics.laneGap
        }
        for c in project.captions.indices {
            lanes.append(Lane(content: .captions(c), y: y, height: TimelineMetrics.captionLane))
            y += TimelineMetrics.captionLane + TimelineMetrics.laneGap
        }
        return lanes
    }

    static func height(of lanes: [Lane]) -> CGFloat { (lanes.last.map { $0.y + $0.height } ?? TimelineMetrics.rulerHeight) + 24 }

    /// A clip's rectangle in lanes-area coordinates (x = 0 is time zero).
    static func rect(of clip: Clip, in lane: Lane, scale: TimelineScale) -> CGRect {
        CGRect(x: scale.x(clip.start), y: lane.y, width: max(1, scale.x(clip.end) - scale.x(clip.start)), height: lane.height)
    }
}

/// What's under the pointer. `point` is in lanes-area coordinates.
nonisolated enum TimelineHit: Equatable, Sendable {
    enum Zone: Equatable, Sendable { case body, start, end }

    case ruler
    case clip(ClipID, track: Int, zone: Zone)
    case cue(CaptionID, track: Int)
    case marker(MarkerID)
    /// An empty part of a lane (or below the lanes, `nil`).
    case empty(track: Int?)

    static func at(_ point: CGPoint, project: Project, lanes: [Lane], scale: TimelineScale) -> TimelineHit {
        if point.y < TimelineMetrics.rulerHeight {
            let near = project.markers.min { abs(scale.x($0.time) - point.x) < abs(scale.x($1.time) - point.x) }
            if let near, abs(scale.x(near.time) - point.x) <= 5 { return .marker(near.id) }
            return .ruler
        }
        guard let lane = lanes.first(where: { $0.range.contains(point.y) }) else { return .empty(track: nil) }
        switch lane.content {
        case .captions(let c):
            let cues = project.resolvedCues(project.captions[c])
            if let cue = cues.first(where: { scale.x($0.range.start) <= point.x && point.x < scale.x($0.range.end) }) {
                return .cue(cue.cueID, track: c)
            }
            return .empty(track: nil)
        case .track(let t):
            for clip in project.tracks[t].clips {
                let r = TimelineLayout.rect(of: clip, in: lane, scale: scale)
                // Edges sit just inside the clip, so at a cut each side grabs its own clip; a short clip keeps a body.
                let zone = min(TimelineMetrics.edgeZone, r.width / 3)
                guard point.x >= r.minX && point.x <= r.maxX else { continue }
                if point.x <= r.minX + zone { return .clip(clip.id, track: t, zone: .start) }
                if point.x >= r.maxX - zone { return .clip(clip.id, track: t, zone: .end) }
                return .clip(clip.id, track: t, zone: .body)
            }
            return .empty(track: t)
        }
    }
}

nonisolated enum Snapping {
    /// Every time worth snapping to: clip edges (except `excluding`), markers, the playhead and zero.
    static func targets(in project: Project, playhead: Time, excluding: Set<ClipID> = []) -> [Time] {
        var times: Set<Time> = [.zero, playhead]
        for clip in project.tracks.flatMap(\.clips) where !excluding.contains(clip.id) {
            times.insert(clip.start)
            times.insert(clip.end)
        }
        for marker in project.markers { times.insert(marker.time) }
        return times.sorted()
    }

    /// The target nearest `time`, if it's within `tolerance`.
    static func snap(_ time: Time, to targets: [Time], tolerance: Time) -> Time? {
        let best = targets.min { abs(($0 - time).seconds) < abs(($1 - time).seconds) }
        guard let best, abs((best - time).seconds) <= tolerance.seconds else { return nil }
        return best
    }

    /// How far to shift a dragged span so whichever of its edges lands nearest a target
    /// snaps there. `edges` are the span's edge times after the raw move.
    static func adjustment(for edges: [Time], targets: [Time], tolerance: Time) -> Time? {
        var best: Time?
        for edge in edges {
            guard let hit = snap(edge, to: targets, tolerance: tolerance) else { continue }
            let delta = hit - edge
            if best.map({ abs(delta.seconds) < abs($0.seconds) }) ?? true { best = delta }
        }
        return best
    }
}

/// What a drag in the timeline does.
nonisolated enum EditTool: String, Sendable, CaseIterable {
    /// Click selects, drag moves, edges trim.
    case arrow
    /// Click splits the clip under the pointer.
    case blade
    /// Edges roll the cut, the body slips; with ⌥ the body slides.
    case trim

    var title: String {
        switch self {
        case .arrow: "Select (A)"
        case .blade: "Blade (B)"
        case .trim: "Trim (T)"
        }
    }

    var symbol: String {
        switch self {
        case .arrow: "cursorarrow"
        case .blade: "scissors"
        case .trim: "arrow.left.and.right"
        }
    }
}

/// Plain keys the timeline handles itself (the menu shows them in its titles). Anything
/// with ⌘, ⌃ or ⌥ is left to the menus.
nonisolated enum TimelineKey: Equatable, Sendable {
    case player(PlayerKey)
    case tool(EditTool)
    case toggleSnapping
    case addMarker
    case rippleDelete
    case lift
    case selectClip(next: Bool)
    case deselect

    static func action(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> TimelineKey? {
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return nil }
        // ⌫ is 51, forward delete 117, Esc 53.
        if keyCode == 51 || keyCode == 117 { return modifiers.contains(.shift) ? .lift : .rippleDelete }
        if keyCode == 53 { return .deselect }
        if let scalar = characters.unicodeScalars.first {
            switch Int(scalar.value) {
            case NSUpArrowFunctionKey: return .selectClip(next: false)
            case NSDownArrowFunctionKey: return .selectClip(next: true)
            default: break
            }
        }
        if let key = PlayerKey.action(characters: characters, modifiers: modifiers) { return .player(key) }
        switch characters.lowercased() {
        case "a": return .tool(.arrow)
        case "b": return .tool(.blade)
        case "t": return .tool(.trim)
        case "n": return .toggleSnapping
        case "m": return .addMarker
        default: return nil
        }
    }
}

/// The edit a drag performs, decided on mouse-down from the tool and what was hit.
nonisolated enum DragEdit: Equatable, Sendable {
    case move(Set<ClipID>)
    case trim(ClipID, TrimEdge, ripple: Bool)
    /// The cut between `left` and the clip after it.
    case roll(left: ClipID)
    case slip(ClipID)
    case slide(ClipID)
    case scrub

    var actionName: String {
        switch self {
        case .move: "Move Clip"
        case .trim: "Trim Clip"
        case .roll: "Roll Edit"
        case .slip: "Slip Clip"
        case .slide: "Slide Clip"
        case .scrub: "Scrub"
        }
    }

    static func decide(tool: EditTool, hit: TimelineHit, project: Project, selection: Set<ClipID>, option: Bool) -> DragEdit? {
        switch hit {
        case .ruler: return .scrub
        case .clip(let id, let t, let zone):
            switch (tool, zone) {
            case (.blade, _): return nil
            case (.arrow, .body): return .move(selection.contains(id) ? selection : [id])
            // The primary storyline is magnetic: trims there ripple.
            case (.arrow, .start): return .trim(id, .start, ripple: t == 0)
            case (.arrow, .end): return .trim(id, .end, ripple: t == 0)
            case (.trim, .body): return option ? .slide(id) : .slip(id)
            case (.trim, let edge):
                let clips = project.tracks[t].clips
                guard let i = clips.firstIndex(where: { $0.id == id }) else { return nil }
                if edge == .end, i + 1 < clips.count, clips[i + 1].start == clips[i].end { return .roll(left: id) }
                if edge == .start, i > 0, clips[i - 1].end == clips[i].start { return .roll(left: clips[i - 1].id) }
                return .trim(id, edge == .start ? .start : .end, ripple: false)
            }
        default: return nil
        }
    }

    /// The edges that snap while dragging, after a raw move of `delta`.
    func snappingEdges(in base: Project, delta: Time) -> [Time] {
        switch self {
        case .move:
            let moving = movingClips(in: base)
            let clips = base.tracks.flatMap(\.clips).filter { moving.contains($0.id) }
            guard let lo = clips.map(\.start).min(), let hi = clips.map(\.end).max() else { return [] }
            return [lo + delta, hi + delta]
        case .trim(let id, let edge, _):
            guard let clip = base.clip(id) else { return [] }
            return [(edge == .start ? clip.start : clip.end) + delta]
        case .roll(let left):
            return base.clip(left).map { [$0.end + delta] } ?? []
        case .slide(let id):
            return base.clip(id).map { [$0.start + delta, $0.end + delta] } ?? []
        case .slip, .scrub: return []
        }
    }

    /// The clips that move, so they don't snap to themselves.
    func movingClips(in base: Project) -> Set<ClipID> {
        switch self {
        case .move(let ids): base.expandingGroups(ids)
        case .trim(let id, _, _), .slip(let id), .slide(let id): [id]
        case .roll(let left): [left]
        case .scrub: []
        }
    }

    /// Applies the edit to `base` (the project when the drag began) for a pointer that has
    /// moved `delta` in time and `trackDelta` tracks. Always from the start state, so a drag
    /// never accumulates rounding.
    func apply(to base: Project, delta: Time, trackDelta: Int) throws -> Project {
        var p = base
        switch self {
        case .move(let ids):
            // On the primary storyline a drag reorders (insert); elsewhere it overwrites.
            let reorder = trackDelta == 0 && ids.allSatisfy { base.location(of: $0)?.track == 0 }
            try p.move(ids, by: delta, trackOffset: trackDelta, mode: reorder ? .insert : .overwrite)
        case .trim(let id, let edge, let ripple):
            guard let clip = base.clip(id) else { throw EditError.clipNotFound }
            try p.trim(id, edge: edge, to: (edge == .start ? clip.start : clip.end) + delta, ripple: ripple)
        case .roll(let left): try p.roll(left, by: delta)
        // Dragging right shows earlier media, as in Final Cut.
        case .slip(let id): try p.slip(id, by: Time.zero - delta)
        case .slide(let id): try p.slide(id, by: delta)
        case .scrub: break
        }
        return p
    }
}

/// Timecode for the transport: H:MM:SS:FF on the project's frame grid.
nonisolated enum Timecode {
    static func string(_ time: Time, rate: FrameRate) -> String {
        let frame = max(0, rate.frame(at: time))
        let fps = max(1, Int64(rate.perSecond.rounded()))
        let total = frame / fps
        return String(format: "%d:%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60, frame % fps)
    }

    /// Ruler labels: 0:05, 1:30, or 0:00.50 when ticks are under a second apart.
    static func ruler(_ seconds: Double, step: Double) -> String {
        let whole = Int((seconds + 0.0001).rounded(.down))
        let base = String(format: "%d:%02d", whole / 60, whole % 60)
        return step < 1 ? base + String(format: ".%02d", Int(((seconds - Double(whole)) * 100).rounded())) : base
    }
}
