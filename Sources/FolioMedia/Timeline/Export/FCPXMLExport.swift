import Foundation

/// Final Cut Pro XML (FCPXML 1.10 – 1.14): the first visual track is the primary storyline
/// (with gaps and cross dissolves), other visual tracks are connected clips on lanes 1, 2…,
/// and audio tracks are connected clips on lanes -1, -2…. The subset used here is the same
/// in all five versions; `version` is the attribute Final Cut and Resolve check.
nonisolated enum FCPXMLExport {
    static func data(_ timeline: InterchangeTimeline, version: String) -> Data {
        var writer = Writer(timeline)
        return InterchangeXML.data(writer.root(version: version), doctype: "fcpxml")
    }

    /// An exact reduced time: "0s", "3s", "1001/30000s".
    static func seconds(_ numerator: Int64, over denominator: Int64) -> String {
        guard numerator != 0 else { return "0s" }
        let g = Int64(gcd(Int128(abs(numerator)), Int128(denominator)))
        let (n, d) = (numerator / g, denominator / g)
        return d == 1 ? "\(n)s" : "\(n)/\(d)s"
    }

    struct Writer {
        let t: InterchangeTimeline
        var resources = XMLElement.make("resources")
        var nextID = 2
        var assetIDs: [String: String] = [:]
        var effectIDs: [String: String] = [:]
        var styleCount = 0

        init(_ timeline: InterchangeTimeline) {
            t = timeline
            resources.add(
                "format", nil,
                [
                    "id": "r1", "name": formatName, "frameDuration": frameDuration, "width": "\(t.width)", "height": "\(t.height)",
                    "colorSpace": colorSpaceName,
                ])
        }

        // MARK: Time

        var frameDuration: String { FCPXMLExport.seconds(Int64(t.rate.seconds), over: Int64(t.rate.frames)) }

        func time(frames: Int64) -> String { FCPXMLExport.seconds(frames * Int64(t.rate.seconds), over: Int64(t.rate.frames)) }

        func time(_ value: Time) -> String { time(frames: t.rate.frame(at: t.rate.snap(value))) }

        var formatName: String {
            let rate = t.rate.seconds == 1 ? "\(t.rate.frames)" : "\(Int((t.rate.perSecond * 100).rounded()))"
            return "FFVideoFormat\(t.height)p\(rate)"
        }

        var colorSpaceName: String {
            switch t.colorSpace {
            case .rec709: "1-1-1 (Rec. 709)"
            case .displayP3: "12-1-6 (P3-D65)"
            case .rec2020HLG: "9-18-9 (Rec. 2020 HLG)"
            case .rec2020PQ: "9-16-9 (Rec. 2020 PQ)"
            }
        }

        var audioRate: String {
            switch t.sampleRate {
            case 44100: "44.1k"
            case 88200: "88.2k"
            default: "\(t.sampleRate / 1000)k"
            }
        }

        // MARK: Resources

        mutating func newID() -> String {
            defer { nextID += 1 }
            return "r\(nextID)"
        }

        mutating func asset(_ source: MediaSource) -> String {
            let key = source.id.description
            if let id = assetIDs[key] { return id }
            let id = newID()
            assetIDs[key] = id
            let isAudio = source.kind == .audio
            var attributes: [(String, String)] = [("id", id), ("name", source.name), ("start", "0s")]
            attributes.append(("duration", source.kind == .image ? "0s" : time(source.duration ?? Time(value: 5, timescale: 1))))
            attributes.append(("hasVideo", isAudio ? "0" : "1"))
            if !isAudio { attributes.append(("format", "r1")) }
            attributes.append(("hasAudio", isAudio || source.hasAudio ? "1" : "0"))
            if isAudio || source.hasAudio {
                attributes += [("audioSources", "1"), ("audioChannels", "2"), ("audioRate", "\(t.sampleRate)")]
            }
            let element = XMLElement(name: "asset")
            for (key, value) in attributes { element.addAttribute(XMLNode.attribute(withName: key, stringValue: value) as! XMLNode) }
            element.add("media-rep", nil, ["kind": "original-media", "src": URL(filePath: source.path).absoluteString])
            resources.addChild(element)
            return id
        }

        mutating func effect(_ name: String, uid: String) -> String {
            if let id = effectIDs[name] { return id }
            let id = newID()
            effectIDs[name] = id
            resources.add("effect", nil, ["id": id, "name": name, "uid": uid])
            return id
        }

        // MARK: Elements

        /// The source time shown at timeline frame `frame` inside `clip`.
        func sourceTime(in clip: InterchangeClip, at frame: Int64) -> Time {
            let at = t.rate.time(ofFrame: frame)
            if let piece = clip.segments.first(where: { $0.timeline.contains(at) }) ?? clip.segments.last {
                let into = (at - piece.timeline.start) * piece.speed
                return piece.reversed ? piece.source.end - into : piece.source.start + into
            }
            return clip.sourceStart + (at - t.rate.time(ofFrame: clip.start))
        }

        /// Time inside `clip` for a child anchored at timeline frame `frame` (the clip's own time domain).
        func local(_ clip: InterchangeClip, at frame: Int64) -> Time {
            switch clip.content {
            case .media, .freeze:
                clip.segments.isEmpty ? clip.sourceStart + t.rate.time(ofFrame: frame - clip.start) : sourceTime(in: clip, at: frame)
            default: t.rate.time(ofFrame: frame - clip.start)
            }
        }

        mutating func element(_ clip: InterchangeClip, offset: Time, lane: Int?) -> XMLElement {
            var attributes: [(String, String)] = []
            func set(_ key: String, _ value: String) { attributes.append((key, value)) }
            let element: XMLElement
            switch clip.content {
            case .media, .freeze:
                element = XMLElement(name: "asset-clip")
                let source = clip.source
                set("ref", source.map { asset($0) } ?? "r1")
                set("name", clip.name)
            case .still:
                element = XMLElement(name: "video")
                set("ref", clip.source.map { asset($0) } ?? "r1")
                set("name", clip.name)
            case .title:
                element = XMLElement(name: "title")
                set("ref", effect("Basic Title", uid: ".../Titles.localized/Build In:Out.localized/Basic Title.localized/Basic Title.moti"))
                set("name", clip.name)
            case .color:
                element = XMLElement(name: "video")
                set("ref", effect("Custom", uid: ".../Generators.localized/Solids.localized/Custom.localized/Custom.moti"))
                set("name", clip.name)
            }
            if let lane { set("lane", "\(lane)") }
            set("offset", time(offset))
            set("duration", time(frames: clip.frames))
            switch clip.content {
            case .media: set("start", time(clip.sourceStart))
            case .freeze(let at): set("start", time(at))
            default: set("start", "0s")
            }
            if case .media = clip.content, clip.source?.kind != .audio { set("format", "r1") }
            if case .media = clip.content { set("tcFormat", "NDF") }
            if !clip.enabled { set("enabled", "0") }
            for (key, value) in attributes { element.addAttribute(XMLNode.attribute(withName: key, stringValue: value) as! XMLNode) }

            // Children in schema order: timing, then intrinsic adjustments.
            switch clip.content {
            case .media where !clip.segments.isEmpty:
                let map = element.add("timeMap")
                var points: [(Int64, Time)] = []
                for (i, piece) in clip.segments.enumerated() {
                    let from = t.rate.frame(at: t.rate.snap(piece.timeline.start)) - clip.start
                    let start = piece.reversed ? piece.source.end : piece.source.start
                    points.append((from, start))
                    if i == clip.segments.count - 1 {
                        points.append((clip.frames, piece.reversed ? piece.source.start : piece.source.end))
                    }
                }
                for (frame, source) in points {
                    map.add("timept", nil, ["time": time(frames: frame), "value": time(source), "interp": "linear"])
                }
            case .freeze(let at):
                let map = element.add("timeMap")
                map.add("timept", nil, ["time": "0s", "value": time(at), "interp": "linear"])
                map.add("timept", nil, ["time": time(frames: clip.frames), "value": time(at), "interp": "linear"])
            default: break
            }
            if case .title(let title) = clip.content {
                styleCount += 1
                let id = "ts\(styleCount)"
                element.add("text", nil, [:], [.make("text-style", title.text, ["ref": id])])
                let size = max(1, Int((title.style.size * Double(t.height)).rounded()))
                let color = title.style.color
                let alignment = ["leading": "left", "center": "center", "trailing": "right"][title.style.alignment.rawValue] ?? "center"
                element.add(
                    "text-style-def", nil, ["id": id],
                    [
                        .make(
                            "text-style", nil,
                            [
                                "font": title.style.fontName ?? "Helvetica Neue", "fontSize": "\(size)",
                                "fontFace": title.style.weight.rawValue.capitalized,
                                "fontColor": "\(color.red) \(color.green) \(color.blue) \(color.alpha)", "alignment": alignment,
                            ])
                    ])
            }
            if abs(clip.opacity - 1) > 0.0001, clip.source?.kind != .audio {
                element.add("adjust-blend", nil, ["amount": String(format: "%g", clip.opacity)])
            }
            if abs(clip.volume - 1) > 0.0001, clip.hasSound {
                let db = clip.volume > 0 ? 20 * log10(clip.volume) : -96
                element.add("adjust-volume", nil, ["amount": String(format: "%.2fdB", db)])
            }
            return element
        }

        // MARK: Document

        struct Placed {
            var clip: InterchangeClip?
            var offset: Int64
            var frames: Int64
            var element: XMLElement
        }

        mutating func root(version: String) -> XMLElement {
            let visual = t.visualTracks
            var spine: [Placed] = []
            let spineElement = XMLElement.make("spine")
            func addGap(_ from: Int64, _ to: Int64) {
                let gap = XMLElement.make(
                    "gap", nil, ["name": "Gap", "offset": time(frames: from), "duration": time(frames: to - from), "start": "0s"])
                spineElement.addChild(gap)
                spine.append(Placed(clip: nil, offset: from, frames: to - from, element: gap))
            }
            var cursor: Int64 = 0
            for clip in visual.first?.clips ?? [] {
                if clip.start > cursor { addGap(cursor, clip.start) }
                if clip.transitionMatched, let transition = clip.transitionIn {
                    let length = max(2, t.rate.frame(at: t.rate.snap(transition.duration)))
                    let id = effect("Cross Dissolve", uid: "FxPlug:4731E73A-8DAC-4113-9A30-AE85B1761265")
                    spineElement.add(
                        "transition", nil,
                        [
                            "name": "Cross Dissolve", "offset": time(frames: max(0, clip.start - length / 2)),
                            "duration": time(frames: length),
                        ],
                        [.make("filter-video", nil, ["ref": id, "name": "Cross Dissolve"])])
                }
                let element = element(clip, offset: t.rate.time(ofFrame: clip.start), lane: nil)
                spineElement.addChild(element)
                spine.append(Placed(clip: clip, offset: clip.start, frames: clip.frames, element: element))
                cursor = clip.end
            }
            if cursor < t.frames || spine.isEmpty { addGap(cursor, max(t.frames, cursor + 1)) }

            func parent(at frame: Int64) -> Placed? { spine.first { $0.offset <= frame && frame < $0.offset + $0.frames } }
            func anchor(_ time: Int64) -> (Placed, Time)? {
                guard let p = parent(at: time) else { return nil }
                return (p, p.clip.map { local($0, at: time) } ?? self.t.rate.time(ofFrame: time - p.offset))
            }
            var lanes: [(InterchangeTrack, Int)] = []
            for (i, track) in visual.enumerated() where i > 0 { lanes.append((track, i)) }
            for (j, track) in t.audioTracks.enumerated() { lanes.append((track, -(j + 1))) }
            for (track, lane) in lanes {
                for clip in track.clips {
                    guard let (p, at) = anchor(clip.start) else { continue }
                    var item = clip
                    if track.isAudio { item.enabled = clip.enabled && !track.isMuted }
                    p.element.addChild(element(item, offset: at, lane: lane))
                }
            }
            for marker in t.markers {
                guard let (p, at) = anchor(min(marker.frame, max(0, t.frames - 1))) else { continue }
                let name = marker.name.isEmpty ? (marker.kind == .chapter ? "Chapter" : "Marker") : marker.name
                switch marker.kind {
                case .chapter:
                    p.element.add(
                        "chapter-marker", nil, ["start": time(at), "duration": frameDuration, "value": name, "posterOffset": "0s"])
                case .todo:
                    p.element.add("marker", nil, ["start": time(at), "duration": frameDuration, "value": name, "completed": "0"])
                case .standard:
                    p.element.add("marker", nil, ["start": time(at), "duration": frameDuration, "value": name])
                }
            }

            let sequence = XMLElement.make(
                "sequence", nil,
                [
                    "format": "r1", "duration": time(frames: t.frames), "tcStart": "0s", "tcFormat": "NDF", "audioLayout": "stereo",
                    "audioRate": audioRate,
                ],
                [spineElement])
            let project = XMLElement.make("project", nil, ["name": t.name], [sequence])
            let event = XMLElement.make("event", nil, ["name": t.name], [project])
            return .make("fcpxml", nil, ["version": version], [resources, .make("library", nil, [:], [event])])
        }
    }
}
