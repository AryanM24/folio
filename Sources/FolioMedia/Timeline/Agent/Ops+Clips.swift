import FolioKit
import Foundation

/// Clip properties (duration, opacity, blend mode, blur, keyframes with easing), copying
/// settings between clips, swapping media, linking audio and picture, and scene splitting.
nonisolated extension VideoOps {
    /// The easing named after a keyframe's value: `ease_in_out`, `hold`, `ease_out_cubic`…
    static func interpolation(_ name: Any?, _ a: AgentArgs) throws -> Interpolation {
        guard let name else { return .linear }
        guard let s = name as? String else {
            throw a.fail("An easing is a name: \(Interpolation.allCases.map { snake($0.rawValue) }.joined(separator: ", ")).")
        }
        let wanted = s.replacingOccurrences(of: "_", with: "").lowercased()
        if wanted == "smooth" { return .easeInOut }
        guard let found = Interpolation.allCases.first(where: { $0.rawValue.lowercased() == wanted }) else {
            throw a.fail("Unknown easing “\(s)”. Easings: \(Interpolation.allCases.map { snake($0.rawValue) }.joined(separator: ", ")).")
        }
        return found
    }

    /// Replaces the keyframes of a numeric property with `[[t, value, ease?], …]` (an empty list clears them).
    private static func setNumeric(
        _ rows: [[Any]], _ path: WritableKeyPath<Clip, Keyframed<Double>>, on clip: inout Clip, _ a: AgentArgs, _ rate: FrameRate,
        convert: (Double) -> Double = { $0 }
    ) throws {
        var prop = clip[keyPath: path]
        prop.setConstant(prop.value)
        for row in rows {
            guard row.count >= 2, let t = row[0] as? NSNumber, let v = row[1] as? NSNumber else {
                throw a.fail("Keyframes are [t, value, ease?] rows.")
            }
            prop.set(
                convert(v.doubleValue), at: rate.snap(Time(seconds: max(0, t.doubleValue))),
                interpolation: try interpolation(row.count > 2 ? row[2] : nil, a))
        }
        clip[keyPath: path] = prop
    }

    static func setKeyframes(_ property: String, _ rows: [[Any]], on clip: inout Clip, _ a: AgentArgs, _ rate: FrameRate) throws {
        switch property {
        case "opacity": try setNumeric(rows, \.transform.opacity, on: &clip, a, rate)
        case "rotation": try setNumeric(rows, \.transform.rotation, on: &clip, a, rate)
        case "scale": try setNumeric(rows, \.transform.scale, on: &clip, a, rate)
        case "blur": try setNumeric(rows, \.transform.blurValue, on: &clip, a, rate)
        case "volume_db": try setNumeric(rows, \.audio.volume, on: &clip, a, rate, convert: AudioSettings.gain(decibels:))
        case "pan": try setNumeric(rows, \.audio.pan, on: &clip, a, rate)
        case "position":
            var prop = clip.transform.position
            prop.setConstant(prop.value)
            for row in rows {
                guard row.count >= 3, let t = row[0] as? NSNumber, let x = row[1] as? NSNumber, let y = row[2] as? NSNumber else {
                    throw a.fail("position keyframes are [t, x, y, ease?] rows.")
                }
                prop.set(
                    Vec2(x: x.doubleValue, y: y.doubleValue), at: rate.snap(Time(seconds: max(0, t.doubleValue))),
                    interpolation: try interpolation(row.count > 3 ? row[3] : nil, a))
            }
            clip.transform.position = prop
        case "crop":
            var prop = clip.transform.crop
            prop.setConstant(prop.value)
            for row in rows {
                let n = row.dropFirst().prefix(4).compactMap { ($0 as? NSNumber)?.doubleValue }
                guard row.count >= 5, let t = row[0] as? NSNumber, n.count == 4 else {
                    throw a.fail("crop keyframes are [t, top, left, bottom, right, ease?] rows.")
                }
                prop.set(
                    Insets(top: n[0], left: n[1], bottom: n[2], right: n[3]), at: rate.snap(Time(seconds: max(0, t.doubleValue))),
                    interpolation: try interpolation(row.count > 5 ? row[5] : nil, a))
            }
            clip.transform.crop = prop
        default: throw a.fail("“property” is opacity, rotation, scale, position, crop, blur, volume_db or pan.")
        }
    }

    static let clipOps: [String: OpHandler] = [
        "set_clip": OpHandler(keys: ["clip", "clips", "track", "duration", "ripple", "opacity", "blend_mode", "blur", "name", "enabled"]) {
            a, p, _ in
            let ids = try clipIDs(a, in: p)
            for id in ids {
                if a.has("duration") {
                    try p.setDuration(id, to: try a.requiredTime("duration"), ripple: try a.bool("ripple") ?? false)
                }
                try update(id, in: &p) { clip in
                    if let o = try a.double("opacity", in: 0...1) { clip.transform.opacity.setConstant(o) }
                    if let b = try a.double("blur", in: 0...0.5) { clip.transform.blurValue.setConstant(b) }
                    if let name = try a.string("blend_mode") {
                        if name.lowercased() == "normal" {
                            clip.transform.blendMode = nil
                        } else {
                            clip.transform.blendMode = try a.choice("blend_mode", BlendMode.self)
                        }
                    }
                    if a.has("name") { clip.name = try a.string("name").flatMap { $0.isEmpty ? nil : $0 } }
                    if let on = try a.bool("enabled") { clip.isEnabled = on }
                }
            }
            return ["clips": ids.map(\.description)]
        },
        "set_keyframes": OpHandler(keys: ["clip", "clips", "track", "property", "keyframes"]) { a, p, _ in
            let property = try a.requiredString("property")
            guard let rows = try a.array("keyframes") else {
                throw a.fail("“keyframes” is required: [[t, value, ease?], …] (empty clears).")
            }
            let list = try rows.map { row -> [Any] in
                guard let r = row as? [Any] else { throw a.fail("Each keyframe is a list: [t, value, ease?].") }
                return r
            }
            let rate = p.frameRate
            let ids = try clipIDs(a, in: p)
            for id in ids { try update(id, in: &p) { try setKeyframes(property, list, on: &$0, a, rate) } }
            return ["clips": ids.count]
        },
        "copy_clip_settings": OpHandler(keys: ["from", "clip", "clips", "track", "attributes"]) { a, p, _ in
            guard let from = a.values["from"] else { throw a.fail("“from” is required: the clip whose settings are copied.") }
            let sourceID = try clipRef(from, in: p)
            guard let source = p.clip(sourceID), let sourceTrack = p.location(of: sourceID).map({ p.tracks[$0.track] }) else {
                throw EditError.clipNotFound
            }
            var attributes: ClipAttributes = []
            for item in try a.array("attributes") ?? ["transform", "effects", "audio", "transitions"] {
                switch item as? String {
                case "transform": attributes.insert(.transform)
                case "effects": attributes.insert(.effects)
                case "audio": attributes.insert(.audio)
                case "transitions": attributes.insert(.transitions)
                default: throw a.fail("“attributes” are transform, effects, audio, transitions.")
                }
            }
            let targets = try clipIDs(a, in: p).filter { $0 != sourceID }
            for id in targets {
                guard let t = p.location(of: id)?.track, p.tracks[t].kind.isVisual == sourceTrack.kind.isVisual else {
                    throw a.fail("Settings copy between picture clips or between sound clips, not across.")
                }
            }
            try p.pasteAttributes(from: source, to: Set(targets), attributes)
            return ["copied_to": targets.count]
        },
        "swap_media": OpHandler(keys: ["clip", "source"]) { a, p, context in
            let id = try clipIDs(a, in: p)[0]
            let new = try await sourceID(a, in: &p, context: context)
            guard let media = p.source(new) else { throw EditError.sourceNotFound }
            let changed = try p.swapMedia(id, to: media)
            return ["clips": changed.map(\.description), "source": new.description]
        },
        "link": OpHandler(keys: ["clips"]) { a, p, _ in
            let ids = Set(try clipIDs(a, in: p))
            guard ids.count >= 2 else { throw a.fail("Link needs two or more clips.") }
            _ = try p.link(ids)
            return ["linked": p.expandingGroups(ids).count]
        },
        "unlink": OpHandler(keys: ["clip", "clips"]) { a, p, _ in
            let ids = Set(try clipIDs(a, in: p))
            try p.unlink(ids)
            return ["unlinked": ids.count]
        },
        "detect_scenes": OpHandler(keys: ["clip", "clips", "track", "threshold", "min_shot_s"]) { a, p, context in
            var parameters = SceneDetection.Parameters()
            if let t = try a.double("threshold", in: 0.01...1) { parameters.threshold = t }
            if let m = try a.double("min_shot_s", in: 0.1...60) { parameters.minimumShot = Time(seconds: m) }
            let ids =
                a.has("clip") || a.has("clips") || a.has("track") ? try clipIDs(a, in: p) : try clipIDs(AgentArgs(["clips": "all"]), in: p)
            var cuts: [(TrackID, Time)] = []
            var cache: [SourceID: [Time]] = [:]
            for (n, id) in ids.enumerated() {
                guard let clip = p.clip(id), let sourceID = clip.sourceID, clip.content.usesSourceTime, let source = p.source(sourceID),
                    let t = p.location(of: id)?.track
                else { continue }
                guard p.tracks[t].kind.isVisual, source.kind == .video else { continue }
                if cache[sourceID] == nil {
                    cache[sourceID] = try await SceneDetection.cuts(in: try readable(source), parameters: parameters) {
                        context.progress?((Double(n) + $0) / Double(max(1, ids.count)), "finding scenes")
                    }
                }
                let frame = p.frameDuration
                for cut in cache[sourceID] ?? [] {
                    guard let at = clip.timelineRange(forSource: TimeRange(start: cut, duration: frame))?.start else { continue }
                    let snapped = p.snap(at)
                    if snapped > clip.start, snapped < clip.end { cuts.append((p.tracks[t].id, snapped)) }
                }
            }
            var made = 0
            for (track, at) in cuts { made += try p.split(at: at, tracks: [track]).count }
            return ["cuts": cuts.count, "splits": made]
        },
    ]
}
