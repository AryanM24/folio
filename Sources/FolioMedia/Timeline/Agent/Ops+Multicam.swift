import FolioKit
import Foundation

/// Multicam: sync several recordings by timecode or by their sound, cut between angles, and
/// take the group apart again.
nonisolated extension VideoOps {
    /// A group by `group` (id or name), by any of its clips (`clip`), or the only one.
    static func multicamRef(_ a: AgentArgs, in p: Project) throws -> MulticamGroup {
        if let text = try a.string("group") {
            if let uuid = UUID(uuidString: text), let g = p.multicam(MulticamID(uuid)) { return g }
            if let g = p.multicams?.first(where: { $0.name.caseInsensitiveCompare(text) == .orderedSame }) { return g }
            throw a.fail("No multicam group “\(text)”.")
        }
        if a.has("clip") {
            guard let g = p.multicam(of: try clipRef(a.values["clip"]!, in: p)) else {
                throw a.fail("That clip isn't part of a multicam group.")
            }
            return g
        }
        guard let groups = p.multicams, !groups.isEmpty else { throw a.fail("This timeline has no multicam group.") }
        guard groups.count == 1 else {
            throw a.fail("Several multicam groups: give “group” (\(groups.map(\.name).joined(separator: ", "))) or a “clip”.")
        }
        return groups[0]
    }

    static func multicamJSON(_ g: MulticamGroup, in p: Project, window: TimeRange? = nil) -> [String: Any] {
        let rows = p.multicamProgram(g.id).filter { window.map($0.range.overlaps) ?? true }
        return [
            "group": g.id.description, "name": g.name, "master": g.master, "origin_s": g.origin.json,
            "program_track": p.track(g.program)?.name ?? "",
            "members": g.members.map { m in
                var o: [String: Any] = [
                    "label": m.label, "kind": m.kind.rawValue, "offset_s": m.offset.json, "master": m.label == g.master,
                    "source": p.source(m.source)?.name ?? m.source.description,
                ]
                if let c = m.confidence { o["confidence"] = VideoAgent.round3(c) }
                if let method = m.method { o["method"] = method }
                if let t = m.track, let track = p.track(t) { o["track"] = track.name }
                return o
            },
            "program": rows.map { [$0.angle, $0.range.start.json, $0.range.end.json] as [Any] },
        ]
    }

    static let multicamOps: [String: OpHandler] = [
        "create_multicam": OpHandler(keys: ["members", "name", "master", "at", "sync", "max_lag_s", "min_confidence"]) { a, p, context in
            guard let list = try a.array("members"), list.count >= 2 else { throw a.fail("“members” needs at least two recordings.") }
            let mode = try a.string("sync") ?? "auto"
            guard ["auto", "timecode", "audio"].contains(mode) else { throw a.fail("“sync” is auto, timecode or audio.") }
            let maxLag = try a.double("max_lag_s", in: 1...3600) ?? 240
            let minConfidence = try a.double("min_confidence", in: 0...1) ?? 0.25
            struct Member {
                var source: MediaSource
                var label: String
                var kind: MulticamGroup.Kind
                var pinned: Double?
            }
            var members: [Member] = []
            for item in list {
                guard let o = item as? [String: Any] else { throw a.fail("Each member is {source, kind, label?, offset_s?}.") }
                let m = AgentArgs(o, context: a.context + " › member")
                try m.only(["source", "kind", "label", "offset_s"])
                let id = try await sourceID(m, in: &p, context: context)
                guard let source = p.source(id) else { throw EditError.sourceNotFound }
                let kind = try m.choice("kind", MulticamGroup.Kind.self) ?? (source.kind == .audio ? .mic : .angle)
                if kind != .mic, source.kind != .video { throw m.fail("“\(source.name)” has no picture, so it can only be a mic.") }
                if kind != .angle, !(source.kind == .audio || source.hasAudio) { throw m.fail("“\(source.name)” has no sound to play.") }
                let label = try m.string("label") ?? URL(filePath: source.name).deletingPathExtension().lastPathComponent
                members.append(Member(source: source, label: label, kind: kind, pinned: try m.double("offset_s")))
            }
            let masterText = try a.string("master")
            let master =
                members.first {
                    masterText != nil && ($0.label.caseInsensitiveCompare(masterText!) == .orderedSame || $0.source.name == masterText)
                }
                ?? members.first { $0.kind != .angle } ?? members[0]
            if let masterText, master.label.caseInsensitiveCompare(masterText) != .orderedSame, master.source.name != masterText {
                throw a.fail("The master “\(masterText)” isn't a member.")
            }
            let canHear = { (m: Member) in m.source.kind == .audio || m.source.hasAudio }
            var masterEnvelope: [Float]?
            var masterTimecode: Double?
            var inputs: [MulticamInput] = []
            for (n, member) in members.enumerated() {
                context.progress?(Double(n) / Double(members.count), "syncing \(member.label)")
                var offset = 0.0, confidence: Double?, method = AudioSync.Method.master
                if member.label == master.label {
                    method = .master
                } else if let pinned = member.pinned {
                    (offset, method) = (pinned, .pinned)
                } else {
                    var found = false
                    if mode != "audio" {
                        if masterTimecode == nil { masterTimecode = await SourceTimecode.start(of: try readable(master.source)) }
                        if let reference = masterTimecode, let own = await SourceTimecode.start(of: try readable(member.source)) {
                            (offset, method, found) = (own - reference, .timecode, true)
                            confidence = 1
                        }
                    }
                    if !found {
                        guard mode != "timecode" else {
                            throw a.fail(
                                "“\(member.label)” and “\(master.label)” don't both carry timecode; use sync auto or audio, or give offset_s."
                            )
                        }
                        guard canHear(member), canHear(master) else {
                            throw a.fail("“\(member.label)” can't be synced by sound (no audio); give its offset_s.")
                        }
                        if masterEnvelope == nil { masterEnvelope = try await AudioSync.envelope(of: try readable(master.source)) }
                        let own = try await AudioSync.envelope(of: try readable(member.source))
                        guard let match = AudioSync.match(own, to: masterEnvelope ?? [], maxLag: maxLag), match.confidence >= minConfidence
                        else {
                            throw a.fail(
                                "Couldn't line up “\(member.label)” with “\(master.label)” by sound (not enough in common). Give its offset_s, or lower min_confidence."
                            )
                        }
                        (offset, confidence, method) = (match.offset, match.confidence, .audio)
                    }
                }
                inputs.append(
                    MulticamInput(
                        source: member.source, label: member.label, kind: member.kind, offset: Time(seconds: offset),
                        confidence: confidence,
                        method: method.rawValue))
            }
            let name = try a.string("name") ?? "Multicam \((p.multicams?.count ?? 0) + 1)"
            let at = p.snap(try a.time("at") ?? p.duration)
            let id = try p.createMulticam(name: name, members: inputs, master: master.label, at: at)
            guard let group = p.multicam(id) else { throw EditError.invalid("The group wasn't created.") }
            return multicamJSON(group, in: p)
        },
        "change_cam": OpHandler(keys: ["group", "clip", "entries"]) { a, p, _ in
            let group = try multicamRef(a, in: p)
            guard let entries = try a.array("entries"), !entries.isEmpty else {
                throw a.fail("“entries” is required: [{range: [start_s, end_s], angle}, …].")
            }
            var switched = 0
            var skipped: [[String: Any]] = []
            for item in entries {
                guard let o = item as? [String: Any] else { throw a.fail("Each entry is {range, angle}.") }
                let e = AgentArgs(o, context: a.context + " › entry")
                try e.only(["range", "angle"])
                guard let r = try e.numbers("range"), r.count == 2, r[1] > r[0], r[0] >= 0 else {
                    throw e.fail("“range” is [start_s, end_s] on the timeline.")
                }
                let angle = try e.requiredString("angle")
                let result = try p.switchAngle(
                    group: group.id, to: angle, range: TimeRange(start: Time(seconds: r[0]), end: Time(seconds: r[1])))
                if result.applied != nil { switched += 1 }
                for gap in result.skipped { skipped.append(["angle": angle, "start_s": gap.start.json, "end_s": gap.end.json]) }
            }
            var out: [String: Any] = ["switched": switched]
            if !skipped.isEmpty { out["skipped"] = skipped }
            if let g = p.multicam(group.id) {
                out["program"] = p.multicamProgram(g.id).map { [$0.angle, $0.range.start.json, $0.range.end.json] as [Any] }
            }
            return out
        },
        "get_multicam": OpHandler(keys: ["group", "clip", "start", "end"]) { a, p, _ in
            let g = try multicamRef(a, in: p)
            let window =
                (try a.time("start") != nil || a.has("end"))
                ? TimeRange(start: try a.time("start") ?? .zero, end: try a.time("end") ?? p.duration) : nil
            return multicamJSON(g, in: p, window: window)
        },
        "dissolve_multicam": OpHandler(keys: ["group", "clip"]) { a, p, _ in
            let g = try multicamRef(a, in: p)
            try p.dissolveMulticam(g.id)
            return ["dissolved": g.name]
        },
    ]
}
