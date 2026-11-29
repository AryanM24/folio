import FolioKit
import Foundation

/// The edit ops agents send to `folio_video_edit`: each is a JSON object with an `op` name,
/// applied in order to one copy of the project. If any op fails, nothing is saved, and the
/// error names the op. Every op maps onto the editor's own `Project` edits, so an agent's
/// edit and a person's edit obey the same rules (sync-locked ripples, frame-exact times).
nonisolated enum VideoOps {
    struct Context: Sendable {
        var check: VideoAgent.PathCheck
        var progress: VideoAgent.Progress?
    }

    /// Ops, with their keys, for errors and `folio video ops`.
    static let catalog: [String: Set<String>] = [
        "add_source": ["path"],
        "append": ["source", "track", "in", "out", "ranges"],
        "insert": ["source", "track", "at", "in", "out", "mode"],
        "split": ["at", "clip", "track"],
        "trim": ["clip", "edge", "to", "ripple"],
        "delete": ["clip", "clips", "track", "ripple"],
        "delete_range": ["start", "end", "tracks", "ripple"],
        "move": ["clip", "clips", "track", "to", "by", "to_track", "mode"],
        "close_gaps": ["track"],
        "remove_silence": ["threshold_db", "min_s", "padding_s"],
        "remove_fillers": ["include_like"],
        "transcribe": ["language"],
        "captions": ["language", "burn_in", "style", "max_words", "max_s", "regenerate", "enabled"],
        "speed": ["clip", "clips", "track", "speed", "preserve_pitch"],
        "speed_ramp": ["clip", "segments", "preserve_pitch"],
        "reverse": ["clip", "clips", "reversed"],
        "freeze": ["at", "duration", "track"],
        "transition": ["clip", "clips", "edge", "kind", "duration", "direction"],
        "transform": [
            "clip", "clips", "track", "fit", "scale", "position", "rotation", "opacity", "crop", "flip_horizontal", "flip_vertical",
            "keyframes", "backdrop",
        ],
        "punch_in": ["clip", "clips", "scale", "at", "duration", "ease", "position"],
        "effect": ["clip", "clips", "track", "target", "type", "params", "enabled"],
        "remove_effect": ["clip", "clips", "track", "target", "type"],
        "log_input": ["source", "sources", "conversion", "exposure"],
        "canvas": ["width", "height", "fps", "color_space", "dynamic_range", "background", "aspect", "quality"],
        "audio": [
            "clip", "clips", "track", "volume_db", "fade_in", "fade_out", "pan", "isolate_voice", "eq", "enabled", "volume_keyframes",
        ],
        "track": ["track", "volume_db", "muted", "hidden", "locked", "sync_locked", "name", "ducking"],
        "add_track": ["kind", "name"],
        "remove_track": ["track"],
        "title": ["text", "at", "duration", "track", "style", "animation_in", "animation_out", "animation_s", "position", "background"],
        "marker": ["at", "name", "kind", "duration", "note", "color"],
        "detach_audio": ["clip", "clips"],
        "normalize_loudness": ["target_lufs", "ceiling_dbfs"],
    ]

    static func apply(_ ops: [[String: Any]], to p: inout Project, context: Context) async throws -> [[String: Any]] {
        var results: [[String: Any]] = []
        for (n, raw) in ops.enumerated() {
            guard let name = raw["op"] as? String else { throw FolioError("op \(n): every op needs an \"op\" name.") }
            guard let keys = catalog[name] ?? extensions[name]?.keys else {
                let all = Set(catalog.keys).union(extensions.keys).sorted()
                throw FolioError("op \(n): unknown op “\(name)”. Ops: \(all.joined(separator: ", ")).")
            }
            var values = raw
            values["op"] = nil
            let args = AgentArgs(values, context: "op \(n) (\(name))")
            try args.only(keys)
            do {
                var result: [String: Any]
                if let handler = extensions[name] {
                    result = try await handler.apply(args, &p, context)
                } else {
                    result = try await apply(name, args, to: &p, context: context)
                }
                result["op"] = name
                results.append(result)
            } catch let error as FolioError where error.message.hasPrefix("op ") {
                throw error
            } catch {
                throw args.fail(error.localizedDescription)
            }
            context.progress?(Double(n + 1) / Double(ops.count), name)
        }
        let problems = p.problems
        guard problems.isEmpty else { throw FolioError("The edit would break the project: \(problems.joined(separator: "; ")).") }
        return results
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func apply(_ name: String, _ a: AgentArgs, to p: inout Project, context: Context) async throws -> [String: Any] {
        let rate = p.frameRate
        switch name {
        case "add_source":
            let id = try await addSource(try a.requiredString("path"), to: &p, context: context)
            return ["source": id.description]

        case "append", "insert":
            let source = try await sourceID(a, in: &p, context: context)
            guard let media = p.source(source) else { throw EditError.sourceNotFound }
            let track = try trackID(a.values["track"], in: p, for: media)
            var ranges: [TimeRange?] = []
            if let pairs = try a.pairs("ranges") {
                guard name == "append" else { throw a.fail("“ranges” is for append.") }
                ranges = try pairs.map { try range($0.0, $0.1, a) }
            } else if a.has("in") || a.has("out") {
                let start = try a.double("in") ?? 0
                let end = try a.double("out") ?? media.duration?.seconds ?? (start + 5)
                ranges = [try range(start, end, a)]
            } else {
                ranges = [nil]
            }
            let clips = ranges.map { Clip(source: media, range: $0, frameRate: p.frameRate) }
            let ids: [ClipID]
            if name == "append" {
                ids = try p.append(clips, track: track)
            } else {
                let at = p.snap(try a.requiredTime("at"))
                ids =
                    try (try a.choice("mode", PlacementMode.self) ?? .insert) == .insert
                    ? p.insert(clips, at: at, track: track) : p.overwrite(clips, at: at, track: track)
            }
            return ["clips": ids.map(\.description)]

        case "split":
            let at = try a.requiredTime("at")
            if a.has("clip") { return ["clips": try p.split(try clipIDs(a, in: p)[0], at: at).map(\.description)] }
            let tracks = try a.has("track") ? Set([trackID(a.values["track"], in: p)]) : nil
            return ["clips": try p.split(at: at, tracks: tracks).map(\.description)]

        case "trim":
            let id = try clipIDs(a, in: p)[0]
            let edge = try a.choice("edge", TrimEdge.self) ?? .end
            // "to": "V1" is that track's end: fit a music bed to the cut.
            let to = try (a.values["to"] as? String).map { p.track(try trackID($0, in: p))?.end ?? .zero } ?? a.requiredTime("to")
            let moved = try p.trim(id, edge: edge, to: p.snap(to), ripple: try a.bool("ripple") ?? false)
            return ["clip": id.description, "edge_s": moved.json]

        case "delete":
            let ids = Set(try clipIDs(a, in: p))
            if try a.bool("ripple") ?? true { try p.rippleDelete(clips: ids) } else { try p.lift(clips: ids) }
            return ["deleted": ids.count]

        case "delete_range":
            let r = try range(try a.requiredDouble("start"), try a.requiredDouble("end"), a)
            let window = TimeRange(start: p.snap(r.start), end: p.snap(r.end))
            let tracks = try (a.array("tracks")?.map { try trackID($0, in: p) }).map(Set.init) ?? Set(p.tracks.map(\.id))
            if try a.bool("ripple") ?? true {
                try p.extract(range: window, tracks: tracks)
            } else {
                try p.lift(range: window, tracks: tracks)
            }
            return ["removed_s": window.duration.json]

        case "move":
            let ids = try clipIDs(a, in: p)
            guard let first = ids.compactMap(p.clip).min(by: { $0.start < $1.start }) else { throw EditError.clipNotFound }
            let offset: Time
            if let to = try a.time("to") {
                offset = p.snap(to) - first.start
            } else if let by = try a.double("by") {
                offset = p.snap(Time(seconds: abs(by))) * (by < 0 ? -1 : 1)
            } else {
                offset = .zero
            }
            var trackOffset = 0
            if a.has("to_track"), let from = p.location(of: first.id)?.track,
                let to = p.trackIndex(try trackID(a.values["to_track"], in: p))
            {
                trackOffset = to - from
            }
            try p.move(Set(ids), by: offset, trackOffset: trackOffset, mode: try a.choice("mode", PlacementMode.self) ?? .insert)
            return ["moved": ids.count]

        case "close_gaps":
            let ids = try a.has("track") ? [trackID(a.values["track"], in: p)] : p.tracks.map(\.id)
            for id in ids { try p.closeGaps(in: id) }
            return [:]

        case "remove_silence":
            var parameters = Silence.Parameters()
            if let t = try a.double("threshold_db", in: -90...0) { parameters.threshold = t }
            if let m = try a.double("min_s", in: 0.05...60) { parameters.minimumDuration = Time(seconds: m) }
            if let pad = try a.double("padding_s", in: 0...2) { parameters.padding = Time(seconds: pad) }
            var ranges: [TimeRange] = []
            // Dialogue only: music and effects beds are neither analysed nor cut.
            let dialogue = p.dialogueSources
            let spoken = spokenSources(p).filter { dialogue.contains($0.id) }
            let beds = p.bedTracks
            let before = p.duration(excluding: beds)
            for (n, source) in spoken.enumerated() {
                let quiet = try await Silence.ranges(in: try readable(source), parameters: parameters) {
                    context.progress?((Double(n) + $0) / Double(max(1, spoken.count)), "finding silence")
                }
                ranges += quiet.flatMap { p.timelineRanges(forSource: source.id, range: $0) }
            }
            if !ranges.isEmpty { try p.cut(wordRanges: ranges, padding: .zero, protecting: beds) }
            var result: [String: Any] = ["removed_s": (before - p.duration(excluding: beds)).json, "cuts": merged(ranges).count]
            if !beds.isEmpty { result["left_alone"] = p.tracks.filter { beds.contains($0.id) }.map(\.name) }
            return result

        case "remove_fillers":
            let includeLike = try a.bool("include_like") ?? true
            guard !p.transcripts.isEmpty else { throw a.fail("Transcribe first (op transcribe or captions).") }
            let ranges = p.transcripts.flatMap { t in
                FillerWords.find(in: t, includeLike: includeLike).flatMap { p.timelineRanges(forSource: t.sourceID, range: $0.range) }
            }
            let beds = p.bedTracks
            let before = p.duration(excluding: beds)
            if !ranges.isEmpty { try p.cut(wordRanges: ranges, protecting: beds) }
            return ["removed": ranges.count, "removed_s": (before - p.duration(excluding: beds)).json]

        case "transcribe":
            let found = try await transcribe(p, language: try a.string("language"), context: context)
            for t in found { p.setTranscript(t) }
            return ["words": found.map(\.words.count).reduce(0, +)]

        case "captions":
            return try await captions(a, &p, context: context)

        case "speed":
            guard let speed = try a.double("speed", in: 0.05...20) else { throw a.fail("“speed” is required (1 is normal).") }
            for id in try clipIDs(a, in: p) {
                try p.setSpeed(id, Rational(approximating: speed))
                if let keep = try a.bool("preserve_pitch"), let (t, i) = p.location(of: id) {
                    p.tracks[t].clips[i].retime.preservesPitch = keep
                }
            }
            return [:]

        case "speed_ramp":
            let id = try clipIDs(a, in: p)[0]
            guard let pairs = try a.pairs("segments"), !pairs.isEmpty else {
                throw a.fail("“segments” is required: [[offset_s, speed], …], the first at 0.")
            }
            guard let clip = p.clip(id) else { throw EditError.clipNotFound }
            var retime = clip.retime
            retime.segments = pairs.map { SpeedSegment(start: p.snap(Time(seconds: max(0, $0.0))), speed: Rational(approximating: $0.1)) }
                .sorted { $0.start < $1.start }
            retime.segments[0].start = .zero
            if let keep = try a.bool("preserve_pitch") { retime.preservesPitch = keep }
            try p.retime(id, retime)
            return ["clip": id.description, "duration_s": (p.clip(id)?.duration ?? .zero).json]

        case "reverse":
            for id in try clipIDs(a, in: p) { try p.setReversed(id, try a.bool("reversed") ?? true) }
            return [:]

        case "freeze":
            let track = try trackID(a.values["track"] ?? 0, in: p)
            let id = try p.freezeFrame(
                at: p.snap(try a.requiredTime("at")), track: track, duration: p.snap(try a.time("duration") ?? Time(seconds: 2)))
            return ["clip": id.description]

        case "transition":
            let edge: TrimEdge = try a.string("edge").map { $0 == "out" || $0 == "end" ? .end : .start } ?? .start
            var transition: ClipTransition?
            if try a.string("kind") != "none" {
                var t = ClipTransition(
                    kind: try a.choice("kind", ClipTransition.Kind.self) ?? .dissolve,
                    duration: p.snap(try a.time("duration") ?? Time(seconds: 0.5)))
                if let d = try a.choice("direction", ClipTransition.Direction.self) { t.direction = d }
                transition = t
            }
            var applied: [[String: Any]] = []
            for id in try clipIDs(a, in: p) {
                let set = try p.setTransition(transition, on: id, edge: edge)
                applied.append(["clip": id.description, "duration_s": set?.duration.json ?? 0])
            }
            return ["transitions": applied]

        case "transform":
            let ids = try clipIDs(a, in: p)
            for id in ids { try update(id, in: &p) { clip in try transform(a, &clip, frame: rate) } }
            return [:]

        case "punch_in":
            let scale = try a.double("scale", in: 0.1...10) ?? 1.15
            let position = try a.numbers("position")
            for id in try clipIDs(a, in: p) {
                try update(id, in: &p) { clip in
                    let at = rate.snap(try a.time("at") ?? .zero)
                    if let duration = try a.time("duration"), duration > .zero {
                        let ease: Interpolation = try a.choice("ease", Interpolation.self) ?? .easeInOut
                        let from = clip.transform.scale.value(at: at)
                        clip.transform.scale.set(from, at: at, interpolation: ease)
                        clip.transform.scale.set(scale, at: at + rate.snap(duration))
                    } else if at > .zero {
                        let from = clip.transform.scale.value(at: at)
                        clip.transform.scale.set(from, at: .zero, interpolation: .hold)
                        clip.transform.scale.set(scale, at: at, interpolation: .hold)
                    } else {
                        clip.transform.scale.setConstant(scale)
                    }
                    if let position, position.count == 2 { clip.transform.position.setConstant(Vec2(x: position[0], y: position[1])) }
                }
            }
            return [:]

        case "effect", "remove_effect":
            let type = try a.requiredString("type")
            let kind =
                name == "effect" ? try effect(type, try a.object("params") ?? AgentArgs([:], context: a.context), context: context) : nil
            let enabled = try a.bool("enabled") ?? true
            func change(_ effects: inout [Effect]) {
                let existing = effects.firstIndex { key(of: $0.kind) == (kind.map(key) ?? type) }
                guard let kind else {
                    effects.removeAll { key(of: $0.kind) == type || key(of: $0.kind).hasPrefix(type + ":") }
                    return
                }
                var e = Effect(kind)
                e.isEnabled = enabled
                if let existing {
                    e.id = effects[existing].id
                    e.maskIDs = effects[existing].maskIDs
                    effects[existing] = e
                } else {
                    effects.append(e)
                }
            }
            if try a.string("target") == "master" {
                var master = p.settings.masterEffects ?? []
                change(&master)
                p.settings.masterEffects = master.isEmpty ? nil : master
                return ["target": "master"]
            }
            let ids = try clipIDs(a, in: p)
            for id in ids { try update(id, in: &p) { change(&$0.effects) } }
            return ["clips": ids.count]

        case "log_input":
            let ids: [SourceID]
            if let list = try a.array("sources") {
                ids = try list.map { try sourceRef($0, in: p) }
            } else if let one = a.values["source"] {
                ids = (one as? String) == "all" ? p.sources.filter { $0.kind == .video }.map(\.id) : [try sourceRef(one, in: p)]
            } else {
                ids = p.sources.filter { $0.log != nil }.map(\.id)
            }
            let clear = try a.string("conversion") == "off"
            for id in ids {
                guard let i = p.sources.firstIndex(where: { $0.id == id }) else { continue }
                if clear {
                    p.sources[i].log = nil
                    continue
                }
                var input = p.sources[i].log ?? LogInput()
                if let c = try a.choice("conversion", LogInput.Conversion.self) { input.conversion = c }
                if let e = try a.double("exposure", in: -6...6) { input.exposure = e }
                p.sources[i].log = input
            }
            return ["sources": ids.map(\.description)]

        case "canvas":
            try applySettings(a, to: &p)
            return ["width": p.settings.canvas.width, "height": p.settings.canvas.height]

        case "audio":
            for id in try clipIDs(a, in: p) {
                try update(id, in: &p) { clip in
                    if let db = try a.double("volume_db", in: -96...24) { clip.audio.volume.setConstant(AudioSettings.gain(decibels: db)) }
                    if let keys = try a.pairs("volume_keyframes") {
                        for (t, db) in keys {
                            clip.audio.volume.set(AudioSettings.gain(decibels: db), at: rate.snap(Time(seconds: max(0, t))))
                        }
                    }
                    if let f = try a.time("fade_in") { clip.audio.fadeIn = min(clip.duration, f) }
                    if let f = try a.time("fade_out") { clip.audio.fadeOut = min(clip.duration, f) }
                    if let pan = try a.double("pan", in: -1...1) { clip.audio.pan.setConstant(pan) }
                    if let iso = try a.bool("isolate_voice") { clip.audio.isolateVoice = iso }
                    if let on = try a.bool("enabled") { clip.audio.isEnabled = on }
                    if let bands = try a.array("eq") { clip.audio.eq = try bands.map(eqBand).nilIfEmpty }
                }
            }
            return [:]

        case "track":
            let id = try trackID(a.values["track"], in: p)
            guard let t = p.trackIndex(id) else { throw EditError.trackNotFound }
            if let db = try a.double("volume_db", in: -96...24) { p.tracks[t].volume = AudioSettings.gain(decibels: db) }
            if let b = try a.bool("muted") { p.tracks[t].isMuted = b }
            if let b = try a.bool("hidden") { p.tracks[t].isHidden = b }
            if let b = try a.bool("locked") { p.tracks[t].isLocked = b }
            if let b = try a.bool("sync_locked") { p.tracks[t].isSyncLocked = b }
            if let name = try a.string("name") { p.tracks[t].name = name }
            if a.values["ducking"] is NSNull || (isBool(a.values["ducking"]) && a.values["ducking"] as? Bool == false) {
                p.tracks[t].ducking = nil
            } else if isBool(a.values["ducking"]) {
                p.tracks[t].ducking = p.tracks[t].ducking ?? Ducking()
            } else if let d = try a.object("ducking") {
                var ducking = p.tracks[t].ducking ?? Ducking()
                if let amount = try d.double("amount_db", in: -60...0) { ducking.amount = amount }
                if let fade = try d.time("fade_s") { ducking.fade = fade }
                p.tracks[t].ducking = ducking
            }
            return ["track": id.description]

        case "add_track":
            let kind = try a.choice("kind", Track.Kind.self) ?? .audio
            let id = p.addTrack(kind, name: try a.string("name"))
            return ["track": id.description, "name": p.track(id)?.name ?? ""]

        case "remove_track":
            try p.removeTrack(try trackID(a.values["track"], in: p))
            return [:]

        case "title":
            return try title(a, &p)

        case "marker":
            let id = p.addMarker(
                at: p.snap(try a.requiredTime("at")), name: try a.string("name") ?? "",
                kind: try a.choice("kind", Marker.Kind.self) ?? .standard)
            try setMarkerDetails(a, id: id, in: &p)
            return ["marker": id.description]

        case "detach_audio":
            return ["clips": try clipIDs(a, in: p).map { try p.detachAudio($0).description }]

        case "normalize_loudness":
            let target = try a.double("target_lufs", in: -40 ... -5) ?? -14
            let ceiling = try a.double("ceiling_dbfs", in: -12...0) ?? -1
            let gain = try await VideoRender.normalizeGain(p, target: target, ceiling: ceiling, context: context)
            p.settings.masterGain = (p.settings.masterGain ?? 1) * AudioSettings.gain(decibels: gain.gain)
            return [
                "measured_lufs": VideoAgent.finite(gain.measured.integrated), "peak_dbfs": VideoAgent.finite(gain.measured.peak),
                "gain_db": VideoAgent.round3(gain.gain),
            ]

        default:
            throw a.fail("Not implemented.")
        }
    }

    // MARK: Settings

    static func applySettings(_ a: AgentArgs, to p: inout Project) throws {
        if (a.has("aspect") || a.has("quality")) && (a.has("width") || a.has("height")) {
            throw a.fail("Give width and height, or aspect and quality, not both.")
        }
        if a.has("aspect") || a.has("quality") {
            let current = p.settings.canvas
            var ratio = Double(current.width) / Double(current.height)
            if let text = try a.string("aspect") {
                let parts = text.split(whereSeparator: { ":x/".contains($0) }).compactMap { Double($0) }
                guard (1...2).contains(parts.count), parts.allSatisfy({ $0 > 0 }) else {
                    throw a.fail("“aspect” is width:height, like 16:9, 3:2 or 2.39:1.")
                }
                let (w, h) = (parts[0], parts.count == 2 ? parts[1] : 1)
                guard (0.2...5).contains(w / h) else { throw a.fail("“aspect” is width:height, like 16:9, 3:2 or 2.39:1.") }
                ratio = w / h
            }
            var short = min(current.width, current.height)
            if let quality = try a.string("quality") {
                let edges = ["720p": 720, "1080p": 1080, "2k": 1440, "4k": 2160]
                guard let edge = edges[quality.lowercased()] else { throw a.fail("“quality” is 720p, 1080p, 2K or 4K.") }
                short = edge
            }
            p.settings.canvas =
                ratio >= 1
                ? CanvasSize(width: Int((Double(short) * ratio).rounded()), height: short)
                : CanvasSize(width: short, height: Int((Double(short) / ratio).rounded()))
        }
        if a.has("width") || a.has("height") {
            let w = try a.int("width") ?? p.settings.canvas.width, h = try a.int("height") ?? p.settings.canvas.height
            guard (16...8192).contains(w), (16...8192).contains(h) else { throw a.fail("The canvas must be 16 to 8192 pixels a side.") }
            p.settings.canvas = CanvasSize(width: w, height: h)
        }
        if let fps = try a.double("fps", in: 1...240) {
            guard let rate = MediaImport.frameRate(nearest: fps) else { throw a.fail("“fps” isn't a frame rate.") }
            guard p.tracks.allSatisfy(\.clips.isEmpty) || rate == p.settings.frameRate else {
                throw a.fail("Set the frame rate before adding clips; changing it later would move cuts off the frame grid.")
            }
            p.settings.frameRate = rate
        }
        if let cs = try a.choice("color_space", ColorSpace.self) { p.settings.colorSpace = cs }
        if let range = try a.string("dynamic_range") {
            switch range.lowercased() {
            case "sdr": p.settings.colorSpace = .rec709
            case "hdr", "hdr_hlg": p.settings.colorSpace = .rec2020HLG
            case "hdr_pq": p.settings.colorSpace = .rec2020PQ
            default: throw a.fail("“dynamic_range” is sdr, hdr_hlg or hdr_pq.")
            }
        }
        if let bg = try a.color("background") { p.settings.background = bg }
    }

    // MARK: References

    /// A source by id, path (added if new) or file name.
    static func sourceID(_ a: AgentArgs, in p: inout Project, context: Context) async throws -> SourceID {
        guard let value = a.values["source"] else { throw a.fail("“source” is required (an id from the project, or a path).") }
        if let id = try? sourceRef(value, in: p) { return id }
        guard let path = value as? String, path.contains("/") else { throw a.fail("No source “\(value)” in the project.") }
        return try await addSource(path, to: &p, context: context)
    }

    static func sourceRef(_ value: Any, in p: Project) throws -> SourceID {
        guard let s = value as? String else { throw FolioError("A source is its id or file name.") }
        if let uuid = UUID(uuidString: s), let hit = p.source(SourceID(uuid)) { return hit.id }
        if let hit = p.sources.first(where: { $0.name == s || $0.path == s }) { return hit.id }
        throw FolioError("No source “\(s)” in the project.")
    }

    static func addSource(_ path: String, to p: inout Project, context: Context) async throws -> SourceID {
        let url = try context.check(path, false)
        if let hit = p.sources.first(where: { $0.path == url.path(percentEncoded: false) }) { return hit.id }
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { throw FolioError("No file at \(path).") }
        let source = try await MediaImport.source(for: url)
        p.sources.append(source)
        return source.id
    }

    /// A track by name ("V1"), id or index; `nil` picks the first track that takes `media`
    /// (the primary storyline for pictures).
    static func trackID(_ value: Any?, in p: Project, for media: MediaSource? = nil) throws -> TrackID {
        switch value {
        case let s as String:
            if let uuid = UUID(uuidString: s), let t = p.track(TrackID(uuid)) { return t.id }
            if let t = p.tracks.first(where: { $0.name.caseInsensitiveCompare(s) == .orderedSame }) { return t.id }
            throw FolioError("No track “\(s)”. Tracks: \(p.tracks.map(\.name).joined(separator: ", ")).")
        case let n as NSNumber where !isBool(value):
            guard p.tracks.indices.contains(n.intValue) else { throw FolioError("No track \(n.intValue); there are \(p.tracks.count).") }
            return p.tracks[n.intValue].id
        case nil, is NSNull:
            let wanted: Track.Kind = media?.kind == .audio ? .audio : .video
            guard let t = p.tracks.first(where: { $0.kind == wanted }) ?? p.tracks.first else { throw EditError.trackNotFound }
            return t.id
        default: throw FolioError("A track is its name, id or index.")
        }
    }

    /// `clip` (id, `{track, index}` or `{track, at}`), `clips` (a list of those, or "all"
    /// for every media clip on visual tracks), or `track` (every clip on it).
    static func clipIDs(_ a: AgentArgs, in p: Project) throws -> [ClipID] {
        if let one = a.values["clip"] { return [try clipRef(one, in: p)] }
        if let all = a.values["clips"] as? String, all == "all" {
            return p.tracks.filter(\.kind.isVisual).flatMap(\.clips).filter { $0.content.usesSourceTime }.map(\.id)
        }
        if let list = try a.array("clips") {
            guard !list.isEmpty else { throw a.fail("“clips” is empty.") }
            return try list.map { try clipRef($0, in: p) }
        }
        if a.has("track") {
            let id = try trackID(a.values["track"], in: p)
            return p.track(id)?.clips.map(\.id) ?? []
        }
        throw a.fail("Say which clip: “clip” (id, {track, index} or {track, at}), “clips” (a list or \"all\") or “track”.")
    }

    static func clipRef(_ value: Any, in p: Project) throws -> ClipID {
        if let s = value as? String {
            guard let uuid = UUID(uuidString: s), p.clip(ClipID(uuid)) != nil else { throw FolioError("No clip \(s).") }
            return ClipID(uuid)
        }
        guard let o = value as? [String: Any] else { throw FolioError("A clip is its id, {track, index} or {track, at}.") }
        let args = AgentArgs(o)
        guard let track = p.track(try trackID(o["track"], in: p)) else { throw EditError.trackNotFound }
        if let i = try args.int("index") {
            guard track.clips.indices.contains(i) else {
                throw FolioError("Track \(track.name) has \(track.clips.count) clips; no index \(i).")
            }
            return track.clips[i].id
        }
        let at = try args.requiredTime("at")
        guard let clip = track.clips.first(where: { $0.range.contains(at) }) else {
            throw FolioError("No clip on \(track.name) at \(at.json) s.")
        }
        return clip.id
    }

    static func update(_ id: ClipID, in p: inout Project, _ body: (inout Clip) throws -> Void) throws {
        guard let (t, i) = p.location(of: id) else { throw EditError.clipNotFound }
        guard !p.tracks[t].isLocked else { throw EditError.trackLocked(p.tracks[t].name) }
        try body(&p.tracks[t].clips[i])
    }

    static func range(_ start: Double, _ end: Double, _ a: AgentArgs) throws -> TimeRange {
        guard start >= 0, end > start else { throw a.fail("A range needs 0 ≤ start < end, got [\(start), \(end)].") }
        return TimeRange(start: Time(seconds: start), end: Time(seconds: end))
    }

    static func readable(_ source: MediaSource) throws -> URL {
        switch source.resolve() {
        case .found(let url), .moved(let url), .changed(let url): return url
        case .missing: throw FolioError("“\(source.name)” can't be found at \(source.path).")
        }
    }

    /// Sources with sound on the timeline, leaving out music: a source only on ducked tracks
    /// is a bed, and transcribing it would caption lyrics and duck the music under itself.
    static func spokenSources(_ p: Project) -> [MediaSource] {
        let used = Set(p.tracks.filter { $0.ducking == nil }.flatMap(\.clips).compactMap(\.sourceID))
        return p.sources.filter { used.contains($0.id) && ($0.hasAudio || $0.kind == .audio) }
    }

    // MARK: Speech

    static func transcribe(_ p: Project, language: String?, context: Context) async throws -> [Transcript] {
        let spoken = spokenSources(p)
        guard !spoken.isEmpty else { throw FolioError("There's no clip with sound on the timeline to transcribe.") }
        var found: [Transcript] = []
        for (n, source) in spoken.enumerated() {
            let locale =
                language.map(Locale.init(identifier:)) ?? p.transcript(for: source.id).map { Locale(identifier: $0.locale) } ?? .current
            found.append(
                try await Transcriber.transcribe(try readable(source), source: source.id, locale: locale) { _, f in
                    context.progress?((Double(n) + f) / Double(spoken.count), "transcribing \(source.name)")
                })
        }
        return found
    }

    private static func captions(_ a: AgentArgs, _ p: inout Project, context: Context) async throws -> [String: Any] {
        if p.captions.isEmpty { p.captions.append(CaptionTrack()) }
        var track = p.captions[0]
        if let language = try a.string("language") { track.language = language }
        if let burn = try a.bool("burn_in") { track.burnIn = burn }
        if let on = try a.bool("enabled") { track.isEnabled = on }
        if let words = try a.int("max_words") { track.style.maxWords = min(20, max(1, words)) }
        if let s = try a.double("max_s", in: 0.5...10) { track.style.maxDuration = Time(seconds: s) }
        if let style = try a.object("style") { try captionStyle(style, &track.style) }
        // Letterboxed: sit the captions in the bottom bar rather than across its edge.
        if (try a.object("style"))?.has("margin") != true, let bar = letterboxBar(p) {
            track.style.margin = max(0.01, bar / 2 - track.style.text.size * 0.6)
        }
        let regenerate = try a.bool("regenerate") ?? track.cues.isEmpty
        if regenerate {
            let needed = spokenSources(p).filter { p.transcript(for: $0.id) == nil || a.has("language") }
            if !needed.isEmpty {
                var temp = p
                temp.transcripts.removeAll { t in needed.contains { $0.id == t.sourceID } }
                for t in try await transcribe(temp, language: a.has("language") ? track.language : nil, context: context)
                where needed.contains(where: { $0.id == t.sourceID }) {
                    p.setTranscript(t)
                }
            }
            let rules = CueSplitter.Rules(style: track.style)
            track.cues = p.transcripts.flatMap { CueSplitter.cues(for: $0, rules: rules) }
        }
        p.captions[0] = track
        return ["cues": p.resolvedCues(track).count, "burn_in": track.burnIn]
    }

    /// Height of each letterbox bar as a fraction of the canvas, if the project has one.
    static func letterboxBar(_ p: Project) -> Double? {
        let canvas = Double(p.settings.canvas.width) / Double(p.settings.canvas.height)
        for case .letterbox(let aspect, _) in (p.settings.masterEffects ?? []).filter(\.isEnabled).map(\.kind) where aspect > canvas {
            return (1 - canvas / aspect) / 2
        }
        return nil
    }

    static func captionStyle(_ s: AgentArgs, _ style: inout CaptionStyle) throws {
        try textStyle(s, &style.text)
        if let placement = try s.choice("placement", CaptionStyle.Placement.self) { style.placement = placement }
        if let margin = try s.double("margin", in: 0...0.5) { style.margin = margin }
        if s.values["highlight"] is NSNull { style.highlight = nil } else if let c = try s.color("highlight") { style.highlight = c }
    }

    // MARK: Picture

    private static func transform(_ a: AgentArgs, _ clip: inout Clip, frame: FrameRate) throws {
        if let fit = try a.choice("fit", Transform.Fit.self) { clip.transform.fit = fit }
        if let s = try a.double("scale", in: 0.01...20) { clip.transform.scale.setConstant(s) }
        if let pos = try a.numbers("position") {
            guard pos.count == 2 else { throw a.fail("“position” is [x, y] in canvas fractions from the centre.") }
            clip.transform.position.setConstant(Vec2(x: pos[0], y: pos[1]))
        }
        if let r = try a.double("rotation") { clip.transform.rotation.setConstant(r) }
        if let o = try a.double("opacity", in: 0...1) { clip.transform.opacity.setConstant(o) }
        if let c = try a.object("crop") {
            clip.transform.crop.setConstant(
                Insets(
                    top: try c.double("top") ?? 0, left: try c.double("left") ?? 0, bottom: try c.double("bottom") ?? 0,
                    right: try c.double("right") ?? 0))
        }
        if let f = try a.bool("flip_horizontal") { clip.transform.flipHorizontal = f }
        if let f = try a.bool("flip_vertical") { clip.transform.flipVertical = f }
        if let b = try a.object("backdrop") {
            if let blur = try b.double("blur") {
                clip.transform.backdrop = .blurred(radius: blur)
            } else if let c = try b.color("color") {
                clip.transform.backdrop = .color(c)
            }
        } else if a.values["backdrop"] is NSNull {
            clip.transform.backdrop = nil
        }
        // {"scale": [[t, v, "ease_in_out"], …], "position": [[t, [x, y]], …], "rotation": …, "opacity": …}
        if let k = try a.object("keyframes") {
            for (key, value) in k.values {
                guard let list = value as? [[Any]] else { throw a.fail("keyframes.\(key) must be [[t, value], …].") }
                var keys: [(Time, Any, Interpolation)] = []
                for item in list {
                    guard item.count >= 2, let t = item[0] as? NSNumber else { throw a.fail("keyframes.\(key) must be [[t, value], …].") }
                    let interp =
                        (item.count > 2 ? item[2] as? String : nil).flatMap { name in
                            Interpolation.allCases.first {
                                $0.rawValue.lowercased() == name.replacingOccurrences(of: "_", with: "").lowercased()
                            }
                        } ?? .linear
                    keys.append((frame.snap(Time(seconds: max(0, t.doubleValue))), item[1], interp))
                }
                switch key {
                case "scale", "rotation", "opacity":
                    var prop: Keyframed<Double> =
                        key == "scale" ? clip.transform.scale : key == "rotation" ? clip.transform.rotation : clip.transform.opacity
                    prop.setConstant(prop.value)
                    for (t, v, i) in keys {
                        guard let n = v as? NSNumber else { throw a.fail("keyframes.\(key) values are numbers.") }
                        prop.set(n.doubleValue, at: t, interpolation: i)
                    }
                    if key == "scale" {
                        clip.transform.scale = prop
                    } else if key == "rotation" {
                        clip.transform.rotation = prop
                    } else {
                        clip.transform.opacity = prop
                    }
                case "position":
                    var prop = clip.transform.position
                    prop.setConstant(prop.value)
                    for (t, v, i) in keys {
                        guard let xy = v as? [NSNumber], xy.count == 2 else { throw a.fail("keyframes.position values are [x, y].") }
                        prop.set(Vec2(x: xy[0].doubleValue, y: xy[1].doubleValue), at: t, interpolation: i)
                    }
                    clip.transform.position = prop
                default: throw a.fail("keyframes animate scale, position, rotation or opacity.")
                }
            }
        }
    }

    /// The upsert key: one effect of each type per stack, except LUTs, one per file.
    static func key(of kind: EffectKind) -> String {
        switch kind {
        case .color: "color"
        case .grade: "grade"
        case .lut(let l): "lut:" + l.path
        case .look: "look"
        case .vignette: "vignette"
        case .sharpen: "sharpen"
        case .blur: "blur"
        case .grain: "grain"
        case .chromaKey: "chroma_key"
        case .removeBackground: "remove_background"
        case .redact: "redact"
        case .stabilize: "stabilize"
        case .denoise: "denoise"
        case .letterbox: "letterbox"
        case .stylize(let s): snake(s.kind.rawValue)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity
    static func effect(_ type: String, _ a: AgentArgs, context: Context) throws -> EffectKind {
        switch type {
        case "color":
            try a.only(["exposure", "contrast", "saturation", "vibrance", "temperature", "tint", "highlights", "shadows"])
            var c = ColorAdjustments()
            c.exposure = try a.double("exposure", in: -5...5) ?? 0
            c.contrast = try a.double("contrast", in: 0...4) ?? 1
            c.saturation = try a.double("saturation", in: 0...4) ?? 1
            c.vibrance = try a.double("vibrance", in: -1...1) ?? 0
            c.temperature = try a.double("temperature", in: 1000...20000) ?? 6500
            c.tint = try a.double("tint", in: -150...150) ?? 0
            c.highlights = try a.double("highlights", in: 0...1) ?? 1
            c.shadows = try a.double("shadows", in: -1...1) ?? 0
            return .color(c)
        case "grade":
            try a.only([
                "offset", "lift", "gamma", "gain", "contrast", "pivot", "saturation", "curve", "red_curve", "green_curve", "blue_curve",
                "secondaries", "hue_curves",
            ])
            var g = Grade()
            if let v = try a.triple("offset") { g.offset = v }
            if let v = try a.triple("lift") { g.lift = v }
            if let v = try a.triple("gamma") { g.gamma = v }
            if let v = try a.triple("gain") { g.gain = v }
            g.contrast = try a.double("contrast", in: 0...4) ?? 1
            g.pivot = try a.double("pivot", in: 0...1) ?? g.pivot
            g.saturation = try a.double("saturation", in: 0...4) ?? 1
            let points = { (key: String) in try a.pairs(key)?.map { CurvePoint(x: $0.0, y: $0.1) } ?? [] }
            g.curve = try points("curve")
            g.redCurve = try points("red_curve")
            g.greenCurve = try points("green_curve")
            g.blueCurve = try points("blue_curve")
            g.secondaries = try (a.array("secondaries") ?? []).map { item in
                guard let o = item as? [String: Any] else {
                    throw a.fail("secondaries are objects {hue, width, hue_shift, saturation, luminance}.")
                }
                let s = AgentArgs(o, context: a.context + " › secondary")
                try s.only(["hue", "width", "hue_shift", "saturation", "luminance"])
                return HueAdjustment(
                    hue: try s.requiredDouble("hue"), width: try s.double("width", in: 5...360) ?? 60,
                    hueShift: try s.double("hue_shift", in: -180...180) ?? 0,
                    saturation: try s.double("saturation", in: 0...4) ?? 1, luminance: try s.double("luminance", in: -1...1) ?? 0)
            }
            if let hc = try a.object("hue_curves") {
                try hc.only(["hue_vs_hue", "hue_vs_sat", "hue_vs_lum", "lum_vs_sat"])
                let curve = { (key: String) in
                    try hc.pairs(key)?.map { CurvePoint(x: $0.0, y: $0.1) } ?? []
                }
                var curves = HueCurves()
                curves.hueVsHue = try curve("hue_vs_hue")
                curves.hueVsSat = try curve("hue_vs_sat")
                curves.hueVsLum = try curve("hue_vs_lum")
                curves.lumVsSat = try curve("lum_vs_sat")
                guard [curves.hueVsHue, curves.hueVsSat, curves.hueVsLum, curves.lumVsSat].allSatisfy({ $0.count <= 64 }) else {
                    throw hc.fail("A hue curve holds at most 64 points.")
                }
                g.hueCurves = curves.isNeutral ? nil : curves
            }
            return .grade(g)
        case "lut":
            try a.only(["path", "intensity"])
            let url = try context.check(try a.requiredString("path"), false)
            _ = try CubeLUT(contentsOf: url)  // fail now, not silently at render
            return .lut(
                LUTReference(
                    name: url.deletingPathExtension().lastPathComponent, path: url.path(percentEncoded: false), bookmark: nil,
                    intensity: try a.double("intensity", in: 0...1) ?? 1))
        case "look":
            try a.only(["look", "intensity"])
            guard let look = try a.choice("look", Look.self) else {
                throw a.fail("“look” is required: \(Look.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            return .look(look, intensity: try a.double("intensity", in: 0...1) ?? 1)
        case "vignette":
            try a.only(["intensity", "radius"])
            return .vignette(intensity: try a.double("intensity", in: 0...4) ?? 1, radius: try a.double("radius", in: 0...4) ?? 1)
        case "grain":
            try a.only(["amount"])
            return .grain(amount: try a.double("amount", in: 0...1) ?? 0.3)
        case "blur":
            try a.only(["radius"])
            return .blur(radius: try a.double("radius", in: 0...0.5) ?? 0.01)
        case "sharpen":
            try a.only(["amount"])
            return .sharpen(amount: try a.double("amount", in: 0...4) ?? 0.4)
        case "denoise":
            try a.only(["strength"])
            return .denoise(strength: try a.double("strength", in: 0...1) ?? 0.5)
        case "stabilize":
            try a.only(["strength"])
            return .stabilize(strength: try a.double("strength", in: 0...1) ?? 0.7)
        case "letterbox":
            try a.only(["aspect", "color"])
            return .letterbox(aspect: try a.double("aspect", in: 0.2...5) ?? 2.39, color: try a.color("color") ?? .black)
        case "remove_background":
            try a.only(["subject"])
            return .removeBackground(try a.string("subject") == "subject" ? .subject : .people)
        default:
            if let kind = StyleEffect.Kind.allCases.first(where: { snake($0.rawValue) == type }) {
                try a.only(["amount", "size", "angle", "option"])
                let option = try a.string("option")
                if let option, !kind.options.contains(option) {
                    throw a.fail("“option” for \(type) is one of: \(kind.options.joined(separator: ", ")).")
                }
                if option != nil, kind.options.isEmpty { throw a.fail("\(type) takes no “option”.") }
                var style = StyleEffect(
                    kind, amount: try a.double("amount", in: 0...1), size: try a.double("size", in: 0...1),
                    angle: try a.double("angle", in: -360...360), option: option)
                if kind == .lumaKey, option == "bright", !a.has("amount") { style.amount = 0.9 }
                return .stylize(style)
            }
            throw a.fail(
                "Effect types: color, grade, lut, look, vignette, grain, blur, sharpen, denoise, stabilize, letterbox, remove_background, \(StyleEffect.Kind.allCases.map { snake($0.rawValue) }.joined(separator: ", "))."
            )
        }
    }

    // MARK: Sound

    static func eqBand(_ value: Any) throws -> EQBand {
        guard let o = value as? [String: Any] else { throw FolioError("eq bands are objects {kind, frequency, gain_db, q}.") }
        let b = AgentArgs(o, context: "eq band")
        try b.only(["kind", "frequency", "gain_db", "q"])
        return EQBand(
            kind: try b.choice("kind", EQBand.Kind.self) ?? .peak, frequency: try b.double("frequency", in: 10...22000) ?? 1000,
            gain: try b.double("gain_db", in: -30...30) ?? 0, q: try b.double("q", in: 0.1...20) ?? 0.707)
    }

    // MARK: Titles

    static func title(_ a: AgentArgs, _ p: inout Project) throws -> [String: Any] {
        var title = Title(text: try a.requiredString("text"))
        if let s = try a.object("style") { try textStyle(s, &title.style) }
        if let i = try a.choice("animation_in", TitleAnimation.self) { title.animationIn = i }
        if let o = try a.choice("animation_out", TitleAnimation.self) { title.animationOut = o }
        if let d = try a.time("animation_s") { title.animationDuration = p.snap(d) }
        let track: TrackID
        if a.has("track") {
            track = try trackID(a.values["track"], in: p)
        } else if let t = p.tracks.first(where: { $0.kind == .title }) {
            track = t.id
        } else {
            track = p.addTrack(.title, name: "T1")
        }
        var clip = Clip(content: .title(title), duration: p.snap(try a.time("duration") ?? Time(seconds: 3)))
        if let pos = try a.numbers("position"), pos.count == 2 { clip.transform.position.setConstant(Vec2(x: pos[0], y: pos[1])) }
        if let bg = try a.color("background") {
            // A full-frame card: a colour clip under the text on the main storyline would ripple, so the title carries it.
            clip.transform.backdrop = .color(bg)
        }
        let ids = try p.overwrite([clip], at: p.snap(try a.requiredTime("at")), track: track)
        return ["clip": ids.first?.description ?? "", "track": track.description]
    }

    static func textStyle(_ s: AgentArgs, _ style: inout TextStyle) throws {
        if let f = try s.string("font") { style.fontName = f }
        if let w = try s.choice("weight", TextStyle.Weight.self) { style.weight = w }
        if let size = try s.double("size", in: 0.005...0.5) { style.size = size }
        if let c = try s.color("color") { style.color = c }
        if let al = try s.choice("alignment", TextStyle.Alignment.self) { style.alignment = al }
        if let ls = try s.double("letter_spacing", in: -0.5...2) ?? s.double("tracking", in: -0.5...2) { style.letterSpacing = ls }
        if let ls = try s.double("line_spacing", in: -0.5...2) { style.lineSpacing = ls }
        if s.values["gradient"] is NSNull || (s.values["gradient"] as? Bool) == false {
            style.gradient = nil
        } else if let g = try s.object("gradient") {
            try g.only(["from", "to", "angle"])
            var gradient = style.gradient ?? TextGradient()
            if let c = try g.color("from") { gradient.from = c }
            if let c = try g.color("to") { gradient.to = c }
            if let angle = try g.double("angle", in: -360...360) { gradient.angle = angle }
            style.gradient = gradient
        }
        if s.values["stroke"] is NSNull || (s.values["stroke"] as? Bool) == false {
            style.stroke = nil
        } else if let st = try s.object("stroke") {
            style.stroke = TextStroke(color: try st.color("color") ?? .black, width: try st.double("width", in: 0...1) ?? 0.06)
        }
        if s.values["shadow"] is NSNull || (s.values["shadow"] as? Bool) == false {
            style.shadow = nil
        } else if (s.values["shadow"] as? Bool) == true {
            style.shadow = TextShadow()
        } else if let sh = try s.object("shadow") {
            var shadow = TextShadow()
            if let c = try sh.color("color") { shadow.color = c }
            if let r = try sh.double("radius", in: 0...2) { shadow.radius = r }
            if let o = try sh.numbers("offset") {
                guard o.count == 2 else { throw sh.fail("“offset” is [x, y] as fractions of the font size.") }
                shadow.offset = Vec2(x: o[0], y: o[1])
            }
            style.shadow = shadow
        }
        if s.values["box"] is NSNull || (s.values["box"] as? Bool) == false {
            style.box = nil
        } else if (s.values["box"] as? Bool) == true {
            style.box = TextBox()
        } else if let b = try s.object("box") {
            var box = TextBox()
            if let c = try b.color("color") { box.color = c }
            if let pad = try b.double("padding", in: 0...3) { box.padding = pad }
            if let r = try b.double("corner_radius", in: 0...1) { box.cornerRadius = r }
            style.box = box
        }
    }
}

nonisolated extension Array {
    var nilIfEmpty: Self? { isEmpty ? nil : self }
}

nonisolated extension VideoOps {
    /// `duration`, `note` and `color` of a marker; a duration of 0 makes it a one-frame marker again.
    static func setMarkerDetails(_ a: AgentArgs, id: MarkerID, in p: inout Project) throws {
        guard let i = p.markers.firstIndex(where: { $0.id == id }) else { throw FolioError("No such marker.") }
        if a.has("duration") {
            let d = p.snap(try a.requiredTime("duration"))
            p.markers[i].duration = d > .zero ? d : nil
        }
        if let note = try a.string("note") { p.markers[i].note = note.isEmpty ? nil : note }
        if a.has("color") {
            guard let c = try a.color("color") else { return }
            let byte = { (x: Double) in String(format: "%02X", Int((min(max(x, 0), 1) * 255).rounded())) }
            p.markers[i].color = "#" + byte(c.red) + byte(c.green) + byte(c.blue)
        }
    }
}
