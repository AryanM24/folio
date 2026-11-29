import FolioKit
import Foundation

/// Batch forms of the basic edits, so an agent can place, cut, split and move many things in one
/// op instead of one op each, and `sync_clips`, which lines clips up by timecode or sound.
/// Every entry runs through the same single-clip ops as a person's edit would.
nonisolated extension VideoOps {
    /// Runs `ops` as if they were separate ops of this one. A failure names the entry.
    private static func runEntries(
        _ ops: [[String: Any]], label: String, _ a: AgentArgs, _ p: inout Project, _ context: Context
    ) async throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        for (n, op) in ops.enumerated() {
            do {
                out += try await apply([op], to: &p, context: Context(check: context.check, progress: nil))
            } catch let error as FolioError {
                // "op 0 (append): …" is the nested op's own position; the entry's is what helps.
                var reason = error.message
                if reason.hasPrefix("op "), let colon = reason.firstIndex(of: ":") {
                    reason = reason[reason.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
                throw a.fail("\(label) \(n): \(reason)")
            }
        }
        return out
    }

    private static let entryKeys: Set<String> = ["source", "track", "at", "in", "out", "ranges", "mode"]

    static let batchOps: [String: OpHandler] = [
        // Several clips, on several tracks, in one op. `at` places one (mode: overwrite drops it on top, insert
        // makes room and ripples); without `at` it goes after the last clip of its track.
        "add_clips": OpHandler(keys: ["entries", "mode"]) { a, p, context in
            guard let entries = try a.array("entries"), !entries.isEmpty else { throw a.fail("“entries” needs at least one clip.") }
            let defaultMode = try a.string("mode") ?? "overwrite"
            let ops: [[String: Any]] = try entries.map { item in
                guard var o = item as? [String: Any] else { throw a.fail("Each entry is {source, track?, at?, in?, out?, mode?}.") }
                let entry = AgentArgs(o, context: a.context + " › entry")
                try entry.only(entryKeys)
                o["op"] = entry.has("at") ? "insert" : "append"
                if entry.has("at") { o["mode"] = try entry.string("mode") ?? defaultMode }
                return o
            }
            let results = try await runEntries(ops, label: "entry", a, &p, context)
            return ["clips": results.flatMap { $0["clips"] as? [String] ?? [] }, "placed": results.count]
        },

        // Many ranges out of the timeline at once (silences, filler words, a list of mistakes), closing every gap.
        "ripple_delete_ranges": OpHandler(keys: ["ranges", "tracks", "units", "ripple"]) { a, p, context in
            guard let pairs = try a.pairs("ranges"), !pairs.isEmpty else { throw a.fail("“ranges” is a list of [start, end] pairs.") }
            let units = try a.string("units") ?? "seconds"
            guard ["seconds", "frames"].contains(units) else { throw a.fail("“units” is seconds or frames.") }
            let scale = units == "frames" ? 1 / p.frameRate.perSecond : 1
            var spans = try pairs.map { try range($0.0 * scale, $0.1 * scale, a) }
            spans.sort { $0.start < $1.start }
            // Overlaps merge; then the last range goes first, so the earlier ones keep their times.
            var joined: [TimeRange] = []
            for span in spans {
                if let last = joined.last, span.start <= last.end {
                    joined[joined.count - 1] = TimeRange(start: last.start, end: max(last.end, span.end))
                } else {
                    joined.append(span)
                }
            }
            var ops: [[String: Any]] = joined.reversed().map {
                ["op": "delete_range", "start": $0.start.seconds, "end": $0.end.seconds, "ripple": (try? a.bool("ripple")) ?? true]
            }
            if let tracks = a.values["tracks"] { for i in ops.indices { ops[i]["tracks"] = tracks } }
            _ = try await runEntries(ops, label: "range", a, &p, context)
            return ["ranges": joined.count, "removed_s": VideoAgent.round3(joined.reduce(0) { $0 + ($1.end - $1.start).seconds })]
        },

        // Several cut points at once: `times` on a clip or track, or `splits` with a place each.
        "split_clips": OpHandler(keys: ["splits", "times", "clip", "track"]) { a, p, context in
            var cuts: [(at: Double, target: [String: Any])] = []
            if let times = try a.numbers("times") {
                let target: [String: Any] =
                    a.has("clip") ? ["clip": a.values["clip"] as Any] : a.has("track") ? ["track": a.values["track"] as Any] : [:]
                cuts += times.map { ($0, target) }
            }
            for item in try a.array("splits") ?? [] {
                guard let o = item as? [String: Any] else { throw a.fail("Each split is {at, clip?|track?}.") }
                let split = AgentArgs(o, context: a.context + " › split")
                try split.only(["at", "clip", "track"])
                cuts.append((try split.requiredDouble("at"), o.filter { $0.key != "at" }))
            }
            guard !cuts.isEmpty else { throw a.fail("Give “times” (with a clip or track) or “splits”.") }
            // Latest first: a split keeps the original id on the left part, so earlier cuts still find their clip.
            let ops: [[String: Any]] = cuts.sorted { $0.at > $1.at }.map { cut in
                var o = cut.target
                o["op"] = "split"
                o["at"] = cut.at
                return o
            }
            let results = try await runEntries(ops, label: "split", a, &p, context)
            return ["clips": results.flatMap { $0["clips"] as? [String] ?? [] }, "splits": cuts.count]
        },

        // Several moves in one op, applied in order: {clip, to|by, to_track?, mode?}.
        "move_clips": OpHandler(keys: ["moves"]) { a, p, context in
            guard let moves = try a.array("moves"), !moves.isEmpty else { throw a.fail("“moves” needs at least one {clip, to|by}.") }
            let ops: [[String: Any]] = try moves.map { item in
                guard var o = item as? [String: Any] else { throw a.fail("Each move is {clip|clips, to|by, to_track?, mode?}.") }
                o["op"] = "move"
                return o
            }
            let results = try await runEntries(ops, label: "move", a, &p, context)
            return ["moved": results.reduce(0) { $0 + ($1["moved"] as? Int ?? 0) }]
        },

        "sync_clips": OpHandler(keys: ["reference", "clip", "clips", "method", "max_lag_s", "min_confidence"]) { a, p, context in
            guard let reference = a.values["reference"] else { throw a.fail("“reference” is the clip the others line up with.") }
            let referenceID = try clipRef(reference, in: p)
            let targets = try clipIDs(a, in: p).filter { $0 != referenceID }
            guard !targets.isEmpty else { throw a.fail("Say which clips to line up: “clip” or “clips”.") }
            let method = try a.string("method") ?? "auto"
            guard ["auto", "timecode", "audio"].contains(method) else { throw a.fail("“method” is auto, timecode or audio.") }
            let maxLag = try a.double("max_lag_s", in: 1...3600) ?? 120
            let minConfidence = try a.double("min_confidence", in: 0...1) ?? 0.25
            guard let ref = p.clip(referenceID), let refSource = ref.sourceID.flatMap(p.source), ref.content.usesSourceTime else {
                throw a.fail("The reference must be a clip of a video or sound file.")
            }
            guard ref.retime == Retime() else {
                throw a.fail("The reference plays at a changed speed; sync works on clips at normal speed.")
            }
            var refEnvelope: [Float]?
            var refTimecode: Double?
            var shifts: [(ClipID, Time)] = []
            var report: [[String: Any]] = []
            for (n, id) in targets.enumerated() {
                context.progress?(Double(n) / Double(targets.count), "syncing")
                guard let clip = p.clip(id), let source = clip.sourceID.flatMap(p.source), clip.content.usesSourceTime else {
                    throw a.fail("Only clips of video or sound files can be synced.")
                }
                guard clip.retime == Retime() else { throw a.fail("A clip at a changed speed can't be synced; reset its speed first.") }
                // `offset`: where this file's time zero falls on the reference file's clock.
                var offset = 0.0, confidence = 1.0, how = "timecode"
                var found = false
                if method != "audio" {
                    if refTimecode == nil { refTimecode = await SourceTimecode.start(of: try readable(refSource)) }
                    if let r = refTimecode, let own = await SourceTimecode.start(of: try readable(source)) {
                        (offset, found) = (own - r, true)
                    }
                }
                if !found {
                    guard method != "timecode" else { throw a.fail("These clips don't both carry timecode; use method auto or audio.") }
                    let hears = { (s: MediaSource) in s.kind == .audio || s.hasAudio }
                    guard hears(source), hears(refSource) else { throw a.fail("Syncing by sound needs both clips to have audio.") }
                    if refEnvelope == nil { refEnvelope = try await AudioSync.envelope(of: try readable(refSource)) }
                    let own = try await AudioSync.envelope(of: try readable(source))
                    guard let match = AudioSync.match(own, to: refEnvelope ?? [], maxLag: maxLag), match.confidence >= minConfidence else {
                        throw a.fail("Couldn't line the clip up by sound (not enough in common). Lower min_confidence, or move it by hand.")
                    }
                    (offset, confidence, how) = (match.offset, match.confidence, "audio")
                }
                // The target's source time t plays with the reference's source time t + offset.
                let target = ref.start + (clip.sourceStart + Time(seconds: offset) - ref.sourceStart)
                guard target >= .zero else {
                    throw a.fail(
                        "Lined up, the clip would start \(VideoAgent.round3(abs(target.seconds))) s before the timeline begins; trim its head first."
                    )
                }
                shifts.append((id, p.snap(target) - clip.start))
                report.append([
                    "clip": id.description, "shift_s": (p.snap(target) - clip.start).json, "method": how,
                    "confidence": VideoAgent.round3(confidence),
                ])
            }
            // A linked partner moves with its clip, so it must not move again on its own.
            var moved: Set<ClipID> = []
            for (id, delta) in shifts where delta != .zero && !moved.contains(id) {
                try p.move([id], by: delta, mode: .overwrite)
                moved.formUnion(p.expandingGroups([id]))
            }
            return ["synced": report]
        },
    ]
}
