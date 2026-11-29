import FolioKit
public import Foundation

public nonisolated extension VideoAgent {
    /// Applies `ops` (a JSON list) to the project in one step: all of them or, if one fails,
    /// none. `dryRun` checks and reports without saving.
    static func edit(_ project: URL, ops: Data, dryRun: Bool, check: @escaping PathCheck, progress: Progress? = nil) async throws -> Data {
        guard let list = try JSONSerialization.jsonObject(with: ops) as? [[String: Any]], !list.isEmpty else {
            throw FolioError("“ops” must be a non-empty list of {\"op\": …} objects.")
        }
        guard list.count <= 2000 else { throw FolioError("At most 2,000 ops per call.") }
        let original = try load(project)
        var p = original
        let results = try await VideoOps.apply(list, to: &p, context: VideoOps.Context(check: check, progress: progress))
        var out = describe(p, at: project, clips: false)
        // The state before goes in the history under an id, so this edit can be taken back (folio_video_history).
        if !dryRun, p != original {
            out["action_id"] =
                (try? ProjectHistory(project: project).record(
                    before: try ProjectFile.encode(original), summary: ProjectHistory.summary(ofOps: list)))?.id
        }
        if !dryRun { try save(p, to: project) }
        out["results"] = results
        out["saved"] = !dryRun
        return try encode(out)
    }
}

public nonisolated extension VideoAgent {
    /// "12:04 long, 58 clips on 4 tracks", for the CLI and text results.
    static func describeLine(_ url: URL) -> String {
        guard let p = try? load(url) else { return "unreadable" }
        let seconds = Int(p.duration.seconds.rounded())
        let clips = p.tracks.map(\.clips.count).reduce(0, +)
        return String(format: "%d:%02d long, %d clips on %d tracks", seconds / 60, seconds % 60, clips, p.tracks.count)
    }
}

nonisolated extension VideoAgent {
    /// The project as an agent reads it: ids to address clips by, times in seconds, sources
    /// with their log settings, and `problems` (always empty after a successful edit).
    static func describe(_ p: Project, at url: URL, clips: Bool = true) -> [String: Any] {
        let s = p.settings
        var settings: [String: Any] = [
            "width": s.canvas.width, "height": s.canvas.height, "fps": round3(s.frameRate.perSecond),
            "color_space": snake(s.colorSpace.rawValue), "master_effects": (s.masterEffects ?? []).map(effectJSON),
        ]
        if let g = s.masterGain { settings["master_gain_db"] = finite(decibels(g)) }
        let sources: [[String: Any]] = p.sources.map { src in
            var o: [String: Any] = [
                "id": src.id.description, "name": src.name, "path": src.path, "kind": src.kind.rawValue, "has_audio": src.hasAudio,
            ]
            if let d = src.duration { o["duration_s"] = d.json }
            if let w = src.width, let h = src.height { o["size"] = [w, h] }
            if let r = src.frameRate { o["fps"] = round3(r.perSecond) }
            if let log = src.log {
                o["log"] = ["profile": snake(log.profile.rawValue), "conversion": snake(log.conversion.rawValue), "exposure": log.exposure]
            }
            if case .missing = src.resolve() { o["missing"] = true }
            return o
        }
        let tracks: [[String: Any]] = p.tracks.enumerated().map { index, t in
            var o: [String: Any] = [
                "id": t.id.description, "index": index, "name": t.name, "kind": t.kind.rawValue, "clip_count": t.clips.count,
                "end_s": t.end.json,
            ]
            if t.isMuted { o["muted"] = true }
            if t.isHidden { o["hidden"] = true }
            if t.isLocked { o["locked"] = true }
            if !t.isSyncLocked { o["sync_locked"] = false }
            if t.volume != 1 { o["volume_db"] = finite(decibels(t.volume)) }
            if let d = t.ducking { o["ducking"] = ["amount_db": d.amount, "fade_s": d.fade.json] }
            if clips { o["clips"] = t.clips.enumerated().map { clipJSON($1, index: $0, in: p) } }
            return o
        }
        var out: [String: Any] = [
            "project": url.path(percentEncoded: false), "duration_s": p.duration.json, "settings": settings, "sources": sources,
            "tracks": tracks, "problems": p.problems,
        ]
        out["captions"] = p.captions.map { c in
            ["language": c.language, "burn_in": c.burnIn, "enabled": c.isEnabled, "cues": p.resolvedCues(c).count] as [String: Any]
        }
        out["transcripts"] = p.transcripts.map {
            ["source": $0.sourceID.description, "language": $0.locale, "words": $0.words.count] as [String: Any]
        }
        out["markers"] = p.markers.map { m in
            var o: [String: Any] = ["id": m.id.description, "time_s": m.time.json, "name": m.name, "kind": m.kind.rawValue]
            if let d = m.duration { o["duration_s"] = d.json }
            if let note = m.note { o["note"] = note }
            if let color = m.color { o["color"] = color }
            return o
        }
        out["timelines"] = p.timelines.map {
            ["id": $0.id.description, "name": $0.name, "active": $0.isActive, "duration_s": $0.duration.json] as [String: Any]
        }
        if let groups = p.multicams { out["multicams"] = groups.map { VideoOps.multicamJSON($0, in: p) } }
        return out
    }

    static func clipJSON(_ c: Clip, index: Int, in p: Project) -> [String: Any] {
        var o: [String: Any] = ["id": c.id.description, "index": index, "start_s": c.start.json, "end_s": c.end.json]
        switch c.content {
        case .media(let s):
            o["source"] = p.source(s)?.name ?? s.description
            o["in_s"] = c.sourceRange.start.json
            o["out_s"] = c.sourceRange.end.json
        case .image(let s): o["image"] = p.source(s)?.name ?? s.description
        case .freeze(let s, let at):
            o["freeze"] = p.source(s)?.name ?? s.description
            o["at_s"] = at.json
        case .color(let rgba): o["color"] = [rgba.red, rgba.green, rgba.blue]
        case .title(let t): o["title"] = t.text
        }
        if !c.isEnabled { o["enabled"] = false }
        if let g = c.groupID { o["link"] = g.description }
        if let stamp = c.multicam { o["multicam"] = ["group": stamp.group.description, "angle": stamp.angle] }
        if let speed = c.retime.constantSpeed, speed != .one { o["speed"] = round3(speed.doubleValue) }
        if c.retime.segments.count > 1 { o["speed_ramp"] = c.retime.segments.map { [$0.start.json, round3($0.speed.doubleValue)] } }
        if c.retime.reversed { o["reversed"] = true }
        if !c.effects.isEmpty { o["effects"] = c.effects.map(effectJSON) }
        if let masks = c.masks, !masks.isEmpty { o["masks"] = VideoOps.maskSummaries(c) }
        if let t = c.transitionIn { o["transition_in"] = [snake(t.kind.rawValue), t.duration.json] as [Any] }
        if let t = c.transitionOut { o["transition_out"] = [snake(t.kind.rawValue), t.duration.json] as [Any] }
        let tr = c.transform
        if !tr.isIdentity {
            var t: [String: Any] = ["fit": tr.fit.rawValue]
            if tr.scale.isAnimated || tr.scale.value != 1 { t["scale"] = tr.scale.isAnimated ? "animated" : tr.scale.value as Any }
            if tr.position.isAnimated || tr.position.value != .zero { t["position"] = [tr.position.value.x, tr.position.value.y] }
            if tr.opacity.isAnimated || tr.opacity.value != 1 {
                t["opacity"] = tr.opacity.isAnimated ? "animated" : tr.opacity.value as Any
            }
            if let blend = tr.blendMode { t["blend_mode"] = snake(blend.rawValue) }
            if let blur = tr.blur { t["blur"] = blur.isAnimated ? "animated" : blur.value as Any }
            o["transform"] = t
        }
        let a = c.audio
        if a.volume.isAnimated || a.volume.value != 1 { o["volume_db"] = finite(decibels(a.volume.value)) }
        if a.fadeIn > .zero { o["fade_in_s"] = a.fadeIn.json }
        if a.fadeOut > .zero { o["fade_out_s"] = a.fadeOut.json }
        if a.isolateVoice { o["isolate_voice"] = true }
        if let nr = a.noiseReduction, nr > 0 { o["noise_reduction"] = round3(nr) }
        if let eq = a.eq { o["eq_bands"] = eq.count }
        if !a.isEnabled { o["audio_enabled"] = false }
        return o
    }

    static func effectJSON(_ e: Effect) -> Any {
        let key = VideoOps.key(of: e.kind)
        return e.isEnabled ? key : "\(key) (off)"
    }
}

public nonisolated extension VideoAgent {
    /// `count` times spread evenly over `start`…`end` (both ends included when there are two or more).
    static func evenTimes(from start: Double, to end: Double, count: Int) -> [Double] {
        let n = min(max(count, 1), 12)
        guard n > 1 else { return [start] }
        return (0..<n).map { round3(start + (end - start) * Double($0) / Double(n - 1)) }
    }
}
