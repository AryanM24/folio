import Foundation

/// Premiere Pro / Final Cut Pro 7 XML ("xmeml" version 4): the timeline as tracks of
/// clip items with positions in frames. Resolve imports it too.
nonisolated enum XMEMLExport {
    static func data(_ timeline: InterchangeTimeline) -> Data {
        var writer = Writer(timeline)
        return InterchangeXML.data(writer.root(), doctype: "xmeml")
    }

    struct Writer {
        let t: InterchangeTimeline
        var clipCount = 0
        var writtenFiles = Set<String>()
        var fileNumbers: [String: Int] = [:]

        init(_ timeline: InterchangeTimeline) { t = timeline }

        // MARK: Pieces

        func rate(_ r: FrameRate? = nil) -> XMLElement {
            let r = r ?? t.rate
            let ntsc = r.seconds != 1
            let base = ntsc ? Int((Double(r.frames) / Double(r.seconds)).rounded()) : Int(r.frames)
            return .make("rate", nil, [:], [.make("timebase", "\(base)"), .make("ntsc", ntsc ? "TRUE" : "FALSE")])
        }

        func timecode() -> XMLElement {
            .make("timecode", nil, [:], [rate(), .make("string", "00:00:00:00"), .make("frame", "0"), .make("displayformat", "NDF")])
        }

        /// Source time to frames at the timeline rate.
        func sf(_ time: Time) -> Int64 { t.rate.frame(at: t.rate.snap(time)) }

        /// A named effect with simple numeric parameters.
        func effect(
            _ name: String, id: String, category: String, type: String, media: String, _ parameters: [(String, String, String)]
        )
            -> XMLElement
        {
            let effect = XMLElement.make(
                "effect", nil, [:],
                [
                    .make("name", name), .make("effectid", id), .make("effectcategory", category), .make("effecttype", type),
                    .make("mediatype", media),
                ])
            for (pid, pname, value) in parameters {
                effect.add(
                    "parameter", nil, ["authoringApp": "PremierePro"],
                    [.make("parameterid", pid), .make("name", pname), .make("value", value)])
            }
            return effect
        }

        func filters(for clip: InterchangeClip, audio: Bool) -> [XMLElement] {
            var out: [XMLElement] = []
            if audio {
                if abs(clip.volume - 1) > 0.0001 {
                    out.append(
                        .make(
                            "filter", nil, [:],
                            [
                                effect(
                                    "Audio Levels", id: "audiolevels", category: "audiolevels", type: "audiolevels", media: "audio",
                                    [("level", "Level", format(clip.volume))])
                            ]))
                }
            } else if abs(clip.opacity - 1) > 0.0001 {
                out.append(
                    .make(
                        "filter", nil, [:],
                        [
                            effect(
                                "Opacity", id: "opacity", category: "motion", type: "motion", media: "video",
                                [("opacity", "opacity", format(clip.opacity * 100))])
                        ]))
            }
            let timelineSeconds = Double(clip.frames) * Double(t.rate.seconds) / Double(t.rate.frames)
            let speed = timelineSeconds > 0 ? clip.sourceDuration.seconds / timelineSeconds : 1
            if !clip.segments.isEmpty, abs(speed - 1) > 0.0001 || clip.reversed {
                out.append(
                    .make(
                        "filter", nil, [:],
                        [
                            effect(
                                "Time Remap", id: "timeremap", category: "motion", type: "motion", media: "video",
                                [
                                    ("variablespeed", "variablespeed", "0"), ("speed", "speed", format(speed * 100)),
                                    ("reverse", "reverse", clip.reversed ? "TRUE" : "FALSE"),
                                ])
                        ]))
            }
            return out
        }

        func format(_ x: Double) -> String {
            let text = String(format: "%.4f", x)
            return text.contains(".") ? String(text.reversed().drop { $0 == "0" }.drop { $0 == "." }.reversed()) : text
        }

        mutating func file(_ source: MediaSource) -> XMLElement {
            let key = source.id.description
            let number = fileNumbers[key] ?? fileNumbers.count + 1
            fileNumbers[key] = number
            let id = "file-\(number)"
            guard writtenFiles.insert(key).inserted else { return .make("file", nil, ["id": id]) }
            let frames = source.duration.map { sf($0) } ?? 1
            let media = XMLElement.make("media")
            if source.kind != .audio {
                media.add(
                    "video", nil, [:],
                    [
                        .make(
                            "samplecharacteristics", nil, [:],
                            [
                                rate(), .make("width", "\(source.width ?? t.width)"), .make("height", "\(source.height ?? t.height)"),
                                .make("anamorphic", "FALSE"), .make("pixelaspectratio", "square"), .make("fielddominance", "none"),
                            ])
                    ])
            }
            if source.kind == .audio || source.hasAudio {
                media.add(
                    "audio", nil, [:],
                    [
                        .make("samplecharacteristics", nil, [:], [.make("depth", "16"), .make("samplerate", "\(t.sampleRate)")]),
                        .make("channelcount", "2"),
                    ])
            }
            return .make(
                "file", nil, ["id": id],
                [
                    .make("name", source.name), .make("pathurl", InterchangeXML.fileURL(source.path)), rate(),
                    .make("duration", "\(frames)"),
                    timecode(), media,
                ])
        }

        // MARK: Items

        mutating func clipItem(_ clip: InterchangeClip, audio: Bool, track: Int) -> XMLElement {
            clipCount += 1
            let inFrame = sf(clip.sourceStart)
            var outFrame = sf(clip.sourceStart + clip.sourceDuration)
            if case .freeze(let at) = clip.content { outFrame = sf(at) + clip.frames }
            var inPoint = inFrame
            if case .freeze(let at) = clip.content { inPoint = sf(at) }
            if case .still = clip.content { (inPoint, outFrame) = (0, clip.frames) }
            let enabled = audio ? clip.enabled && clip.audioEnabled : clip.enabled
            let item = XMLElement.make(
                "clipitem", nil, ["id": "clipitem-\(clipCount)"],
                [
                    .make("name", clip.name), .make("enabled", enabled ? "TRUE" : "FALSE"),
                    .make("duration", "\(max(outFrame - inPoint, clip.frames))"), rate(), .make("start", "\(clip.start)"),
                    .make("end", "\(clip.end)"), .make("in", "\(inPoint)"), .make("out", "\(outFrame)"),
                ])
            if !audio { item.add("alphatype", "none") }
            if let source = clip.source { item.addChild(file(source)) }
            switch clip.content {
            case .still, .freeze: if !audio { item.add("stillframe", "TRUE") }
            default: break
            }
            if audio {
                item.add("sourcetrack", nil, [:], [.make("mediatype", "audio"), .make("trackindex", "\(track)")])
            }
            for filter in filters(for: clip, audio: audio) { item.addChild(filter) }
            return item
        }

        mutating func generatorItem(_ clip: InterchangeClip) -> XMLElement {
            clipCount += 1
            var parameters: [(String, String, String)]
            var name = "Text"
            switch clip.content {
            case .title(let title):
                parameters = [("str", "Text", title.text), ("fontsize", "Size", format(title.style.size * Double(t.height)))]
            case .color(let c):
                name = "Color"
                parameters = [("color", "Color", "\(format(c.red)) \(format(c.green)) \(format(c.blue)) \(format(c.alpha))")]
            default: parameters = []
            }
            let item = XMLElement.make(
                "generatoritem", nil, ["id": "generatoritem-\(clipCount)"],
                [
                    .make("name", clip.name), .make("enabled", clip.enabled ? "TRUE" : "FALSE"), .make("duration", "\(clip.frames)"),
                    rate(),
                    .make("start", "\(clip.start)"), .make("end", "\(clip.end)"), .make("in", "0"), .make("out", "\(clip.frames)"),
                    .make("alphatype", "straight"),
                ])
            item.addChild(
                effect(name, id: name, category: name == "Text" ? "Text" : "Generator", type: "generator", media: "video", parameters))
            return item
        }

        func transition(_ clip: InterchangeClip) -> XMLElement? {
            guard let transition = clip.transitionIn else { return nil }
            let length = max(2, t.rate.frame(at: t.rate.snap(transition.duration)))
            let matched = clip.transitionMatched
            let start = matched ? clip.start - length / 2 : clip.start
            return .make(
                "transitionitem", nil, [:],
                [
                    .make("start", "\(max(0, start))"), .make("end", "\(max(0, start) + length)"),
                    .make("alignment", matched ? "center" : "start-black"), rate(),
                    effect("Cross Dissolve", id: "Cross Dissolve", category: "Dissolve", type: "transition", media: "video", []),
                ])
        }

        func trackElement(enabled: Bool, audio: Bool, _ items: [XMLElement]) -> XMLElement {
            var attributes: KeyValuePairs<String, String> = [:]
            if audio { attributes = ["premiereTrackType": "Stereo"] }
            let element = XMLElement.make("track", nil, attributes, items)
            element.add("enabled", enabled ? "TRUE" : "FALSE")
            element.add("locked", "FALSE")
            return element
        }

        // MARK: Document

        mutating func root() -> XMLElement {
            var videoTracks: [XMLElement] = []
            var audioTracks: [XMLElement] = []
            var companions: [XMLElement] = []
            for track in t.tracks {
                var items: [XMLElement] = []
                var sound: [XMLElement] = []
                for clip in track.clips {
                    switch clip.content {
                    case .title, .color:
                        if !track.isAudio { items.append(generatorItem(clip)) }
                    default:
                        if track.isAudio {
                            items.append(clipItem(clip, audio: true, track: 1))
                        } else {
                            if let transition = transition(clip) { items.append(transition) }
                            items.append(clipItem(clip, audio: false, track: 1))
                            if clip.hasSound { sound.append(clipItem(clip, audio: true, track: 1)) }
                        }
                    }
                }
                if track.isAudio {
                    audioTracks.append(trackElement(enabled: !track.isMuted, audio: true, items))
                } else {
                    videoTracks.append(trackElement(enabled: !track.isHidden, audio: false, items))
                    if !sound.isEmpty { companions.append(trackElement(enabled: !track.isMuted, audio: true, sound)) }
                }
            }
            let format = XMLElement.make(
                "format", nil, [:],
                [
                    .make(
                        "samplecharacteristics", nil, [:],
                        [
                            rate(), .make("width", "\(t.width)"), .make("height", "\(t.height)"), .make("anamorphic", "FALSE"),
                            .make("pixelaspectratio", "square"), .make("fielddominance", "none"),
                        ])
                ])
            let video = XMLElement.make("video", nil, [:], [format] + videoTracks)
            let audioFormat = XMLElement.make(
                "format", nil, [:],
                [.make("samplecharacteristics", nil, [:], [.make("depth", "16"), .make("samplerate", "\(t.sampleRate)")])])
            let audio = XMLElement.make(
                "audio", nil, [:], [.make("numOutputChannels", "2"), audioFormat] + companions + audioTracks)
            let sequence = XMLElement.make(
                "sequence", nil, ["id": "sequence-1"],
                [.make("name", t.name), .make("duration", "\(t.frames)"), rate(), timecode()])
            for marker in t.markers {
                sequence.add(
                    "marker", nil, [:],
                    [
                        .make("comment", marker.note.isEmpty && marker.kind == .chapter ? "Chapter" : marker.note),
                        .make("name", marker.name), .make("in", "\(marker.frame)"), .make("out", "-1"),
                    ])
            }
            sequence.add("media", nil, [:], [video, audio])
            return .make("xmeml", nil, ["version": "4"], [sequence])
        }
    }
}
