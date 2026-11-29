import FolioKit
import Foundation

/// Beat and downbeat detection on a clip's music, optionally dropping markers to cut to.
nonisolated extension VideoOps {
    static let beatOps: [String: OpHandler] = [
        "detect_beats": OpHandler(keys: ["clip", "source", "markers", "beats_per_bar", "limit"]) { a, p, context in
            let source: MediaSource
            var clip: Clip?
            if a.has("clip") {
                let c = try clipRef(a.values["clip"] as Any, in: p)
                guard let found = p.clip(c), let id = found.sourceID, let s = p.source(id) else { throw a.fail("That clip has no media.") }
                (clip, source) = (found, s)
            } else if a.has("source") {
                guard let id = try? sourceRef(a.values["source"] as Any, in: p), let s = p.source(id) else {
                    throw a.fail("No such source in the project.")
                }
                source = s
            } else {
                // The music: the first clip on a ducked track, else the first with sound only.
                let beds = p.tracks.filter { $0.ducking != nil } + p.tracks.filter { $0.kind == .audio }
                guard let found = beds.flatMap(\.clips).first(where: { $0.content.usesSourceTime }), let id = found.sourceID,
                    let s = p.source(id)
                else { throw a.fail("Name a “clip” or “source” with music.") }
                (clip, source) = (found, s)
            }
            let mode = try a.string("markers") ?? "none"
            guard ["none", "beats", "downbeats"].contains(mode) else { throw a.fail("“markers” is none, beats or downbeats.") }
            let bpb = try a.int("beats_per_bar") ?? 4
            guard (2...12).contains(bpb) else { throw a.fail("“beats_per_bar” is 2 to 12.") }
            context.progress?(0, "finding beats")
            guard let grid = try await BeatDetection.grid(in: try readable(source), beatsPerBar: bpb) else {
                throw a.fail("No steady beat found in “\(source.name)”. Beat detection needs music with a pulse.")
            }
            var result = VideoAgent.beatsJSON(grid, limit: max(1, min(5000, try a.int("limit") ?? 1000)))
            guard mode != "none" else { return result }

            // Where each beat plays on the timeline: in the given clip, or the first clip that plays that moment.
            let beats = grid.beats.filter { mode == "beats" || $0.inBar == 1 }
            guard beats.count <= 1000 else { throw a.fail("\(beats.count) markers is too many; use downbeats or a shorter clip.") }
            let tick = Time(value: 1, timescale: 1000)
            var added = 0
            var bar = 0
            for beat in beats {
                let range = TimeRange(start: beat.time, duration: tick)
                let at =
                    clip.flatMap { $0.timelineRange(forSource: range)?.start }
                    ?? p.timelineRanges(forSource: source.id, range: range).first?.start
                if beat.inBar == 1 { bar += 1 }
                guard let at else { continue }
                p.addMarker(at: p.snap(at), name: mode == "beats" ? "Beat \(beat.inBar)" : "Bar \(bar)")
                added += 1
            }
            result["markers_added"] = added
            return result
        }
    ]
}
