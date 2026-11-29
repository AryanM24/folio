import FolioKit
import Foundation

/// `manage_masks`: shape masks, tracked masks and person masks on a clip, that cut the
/// picture or limit effects (a grade on one face) to their inside or outside.
nonisolated extension VideoOps {
    static let maxMasksPerClip = 16

    static let maskOps: [String: OpHandler] = [
        "manage_masks": OpHandler(keys: [
            "action", "clip", "clips", "track", "mask", "kind", "rect", "points", "smooth", "corner_radius", "feather", "opacity", "invert",
            "target", "effects", "name", "enabled", "at", "box", "until", "interval",
        ]) { a, p, _ in
            let action = try a.string("action") ?? "list"
            guard ["add", "update", "remove", "track", "list"].contains(action) else {
                throw a.fail("“action” is add, update, remove, track or list.")
            }
            let ids = try clipIDs(a, in: p)
            guard action == "list" || action == "add" || a.has("mask") || action == "track" else {
                throw a.fail("Say which mask: “mask” (id, name or index).")
            }
            if action == "track" && ids.count != 1 { throw a.fail("Track one clip at a time.") }
            var results: [[String: Any]] = []
            for id in ids {
                try update(id, in: &p) { _ in }  // refuses a locked track
                guard var clip = p.clip(id) else { throw EditError.clipNotFound }
                switch action {
                case "list": results.append(["clip": id.description, "masks": maskSummaries(clip)])
                case "add":
                    guard (clip.masks?.count ?? 0) < maxMasksPerClip else { throw a.fail("A clip holds at most \(maxMasksPerClip) masks.") }
                    var mask = ClipMask()
                    try configure(&mask, a, clip: clip, rate: p.frameRate, creating: true)
                    clip.masks = (clip.masks ?? []) + [mask]
                    try link(a, mask, in: &clip)
                    results.append(["clip": id.description, "mask": mask.id.description])
                case "update":
                    let i = try maskIndex(a.values["mask"], in: clip)
                    var mask = clip.masks![i]
                    try configure(&mask, a, clip: clip, rate: p.frameRate, creating: false)
                    clip.masks![i] = mask
                    if a.has("effects") || a.has("target") { try link(a, mask, in: &clip) }
                    results.append(["clip": id.description, "mask": mask.id.description])
                case "remove":
                    if (a.values["mask"] as? String) == "all" {
                        clip.masks = nil
                        for e in clip.effects.indices { clip.effects[e].maskIDs = nil }
                    } else {
                        let gone = clip.masks![try maskIndex(a.values["mask"], in: clip)].id
                        clip.masks?.removeAll { $0.id == gone }
                        for e in clip.effects.indices { clip.effects[e].maskIDs?.removeAll { $0 == gone } }
                        for e in clip.effects.indices where clip.effects[e].maskIDs?.isEmpty == true { clip.effects[e].maskIDs = nil }
                        if clip.masks?.isEmpty == true { clip.masks = nil }
                    }
                    results.append(["clip": id.description])
                default:  // track
                    results.append(try await track(a, &clip, in: p))
                }
                try update(id, in: &p) { $0 = clip }
            }
            return ids.count == 1 ? results[0] : ["clips": results]
        }
    ]

    // MARK: Reading and setting

    static func maskIndex(_ value: Any?, in clip: Clip) throws -> Int {
        let masks = clip.masks ?? []
        switch value {
        case let s as String:
            if let uuid = UUID(uuidString: s), let i = masks.firstIndex(where: { $0.id.raw == uuid }) { return i }
            if let i = masks.firstIndex(where: { $0.name?.caseInsensitiveCompare(s) == .orderedSame }) { return i }
            throw FolioError("No mask “\(s)” on this clip.")
        case let n as NSNumber where !isBool(value):
            guard masks.indices.contains(n.intValue) else { throw FolioError("No mask \(n.intValue); the clip has \(masks.count).") }
            return n.intValue
        default: throw FolioError("A mask is its id, name or index.")
        }
    }

    static func maskSummaries(_ clip: Clip) -> [[String: Any]] {
        (clip.masks ?? []).enumerated().map { i, m in
            let r = m.rect.value
            var o: [String: Any] = [
                "index": i, "id": m.id.description, "kind": snake(m.kind.rawValue), "target": m.target.rawValue, "invert": m.invert,
                "feather": m.feather.value, "opacity": m.opacity.value, "enabled": m.isEnabled, "tracked": m.isTracked,
                "effects": clip.effects.filter { $0.maskIDs?.contains(m.id) == true }.map { key(of: $0.kind) },
            ]
            if !m.followsSegmentation { o["rect"] = [r.x, r.y, r.width, r.height].map { VideoAgent.round3($0) } }
            if let name = m.name { o["name"] = name }
            if m.rect.isAnimated { o["rect_keyframes"] = m.rect.keys.count }
            if !m.points.isEmpty { o["points"] = m.points.count }
            return o
        }
    }

    /// Sets a keyframed number: at `at` (clip seconds) when given, else for the whole clip.
    private static func put(_ prop: inout Keyframed<Double>, _ value: Double, at: Time?) {
        guard let at else { return prop.setConstant(value) }
        if !prop.isAnimated { prop.set(prop.value, at: .zero) }
        prop.set(value, at: at)
    }

    private static func rect(_ a: AgentArgs, _ key: String) throws -> Rect? {
        guard a.has(key) else { return nil }
        var n: [Double]
        if let list = try? a.numbers(key) {
            n = list
        } else if let o = try a.object(key) {
            n = [try o.requiredDouble("x"), try o.requiredDouble("y"), try o.requiredDouble("width"), try o.requiredDouble("height")]
        } else {
            n = []
        }
        guard n.count == 4, n[2] > 0, n[3] > 0, n.allSatisfy({ $0 > -2 && $0 < 3 }) else {
            throw a.fail("“\(key)” is [x, y, width, height] in fractions of the frame (origin top-left).")
        }
        return Rect(x: n[0], y: n[1], width: n[2], height: n[3])
    }

    private static func configure(_ m: inout ClipMask, _ a: AgentArgs, clip: Clip, rate: FrameRate, creating: Bool) throws {
        let at = try a.time("at").map { rate.snap(min($0, clip.duration)) }
        if let name = try a.string("name") { m.name = name.isEmpty ? nil : name }
        if let kind = try a.choice("kind", ClipMask.Kind.self) { m.kind = kind }
        if let pts = try a.pairs("points") {
            guard (3...256).contains(pts.count), pts.allSatisfy({ $0.0 > -2 && $0.0 < 3 && $0.1 > -2 && $0.1 < 3 }) else {
                throw a.fail("“points” is 3 to 256 [x, y] vertices in fractions of the frame.")
            }
            let xs = pts.map(\.0), ys = pts.map(\.1)
            let box = Rect(
                x: xs.min()!, y: ys.min()!, width: max(0.001, xs.max()! - xs.min()!), height: max(0.001, ys.max()! - ys.min()!))
            m.points = pts.map { Vec2(x: ($0.0 - box.x) / box.width, y: ($0.1 - box.y) / box.height) }
            m.rect.setConstant(box)
            if creating && !a.has("kind") { m.kind = .polygon }
        }
        if let r = try rect(a, "rect") {
            if let at {
                if !m.rect.isAnimated { m.rect.set(m.rect.value, at: .zero) }
                m.rect.set(r, at: at)
            } else {
                m.rect.setConstant(r)
            }
        }
        if m.kind == .polygon && m.points.count < 3 { throw a.fail("A polygon mask needs “points”.") }
        if let r = try a.double("corner_radius", in: 0...0.5) { m.cornerRadius = r }
        if let s = try a.bool("smooth") { m.smooth = s }
        if let f = try a.double("feather", in: 0...0.2) { put(&m.feather, f, at: at) }
        if let o = try a.double("opacity", in: 0...1) { put(&m.opacity, o, at: at) }
        if let i = try a.bool("invert") { m.invert = i }
        if let e = try a.bool("enabled") { m.isEnabled = e }
        if let t = try a.choice("target", ClipMask.Target.self) { m.target = t }
        if a.has("rect") || a.has("points") { m.isTracked = false }
        if creating && a.has("effects") && !a.has("target") { m.target = .effects }
    }

    /// Puts the mask on the listed effects (by key, or "all") and takes it off the rest.
    private static func link(_ a: AgentArgs, _ mask: ClipMask, in clip: inout Clip) throws {
        guard a.has("effects") else { return }
        let wanted: [String]
        if let all = a.values["effects"] as? String, all == "all" {
            wanted = clip.effects.map { key(of: $0.kind) }
        } else {
            wanted = try (a.array("effects") ?? []).map {
                guard let s = $0 as? String else { throw a.fail("“effects” is a list of effect types, like [\"grade\"].") }
                return s
            }
        }
        for e in clip.effects.indices {
            clip.effects[e].maskIDs?.removeAll { $0 == mask.id }
            if wanted.contains(key(of: clip.effects[e].kind)) { clip.effects[e].maskIDs = (clip.effects[e].maskIDs ?? []) + [mask.id] }
            if clip.effects[e].maskIDs?.isEmpty == true { clip.effects[e].maskIDs = nil }
        }
        let keys = Set(clip.effects.map { key(of: $0.kind) })
        if let missing = wanted.first(where: { !keys.contains($0) }) {
            throw a.fail("The clip has no “\(missing)” effect to limit; add it first (effect op).")
        }
    }

    // MARK: Tracking

    private static func track(_ a: AgentArgs, _ clip: inout Clip, in p: Project) async throws -> [String: Any] {
        let i = try maskIndex(a.values["mask"], in: clip)
        guard !clip.masks![i].followsSegmentation else {
            throw a.fail("A person or subject mask follows its target by itself; there is nothing to track.")
        }
        guard case .media(let sourceID) = clip.content, let source = p.source(sourceID) else {
            throw a.fail("Only a clip of a movie can be tracked.")
        }
        let rate = p.frameRate
        let at = rate.snap(min(try a.time("at") ?? .zero, clip.duration))
        let until = rate.snap(min(try a.time("until") ?? clip.duration, clip.duration))
        guard let startTime = clip.sourceTime(atOffset: at) else { throw a.fail("This clip has no source time.") }
        var endTime = clip.sourceTime(atOffset: until) ?? clip.sourceRange.end
        if endTime <= startTime { endTime = clip.sourceRange.end }
        let box = try rect(a, "box") ?? clip.masks![i].rect.value(at: at)
        let interval = Time(seconds: try a.double("interval", in: 0.02...2) ?? 0.1)
        let found = try await ObjectTracker.track(try readable(source), from: box, at: startTime, until: endTime, interval: interval)
        guard let keys = ObjectTracker.keyframes(found.samples, in: clip), keys.isAnimated || found.samples.count == 1 else {
            throw a.fail("The tracked stretch is outside the clip.")
        }
        clip.masks![i].rect = keys
        clip.masks![i].isTracked = true
        var result: [String: Any] = ["mask": clip.masks![i].id.description, "keyframes": keys.keys.count]
        if let lost = found.lostAt {
            let tick = Time(value: 1, timescale: 1000)
            result["lost_at_s"] =
                clip.timelineRange(forSource: TimeRange(start: lost, duration: tick)).map { ($0.start - clip.start).json } ?? NSNull()
            result["warning"] = "The object was lost; the mask holds its last position after that."
        }
        return result
    }
}
