import Foundation

/// Which NLE interchange file to write.
nonisolated enum InterchangeFormat: Sendable, Equatable {
    /// Premiere Pro, Final Cut Pro 7 and DaVinci Resolve read this one.
    case xmeml
    /// Final Cut Pro X and later, and DaVinci Resolve. `version` is "1.10" … "1.14".
    case fcpxml(version: String)

    static let fcpxmlVersions = ["1.10", "1.11", "1.12", "1.13", "1.14"]

    var fileExtension: String { if case .fcpxml = self { "fcpxml" } else { "xml" } }
}

/// One clip as the interchange writers need it: whole frames on the timeline, and the
/// part of the source it plays. Built from the project, so both formats agree.
nonisolated struct InterchangeClip {
    enum Content {
        case media, still, color(RGBA), title(Title)
        /// A held frame of a movie, at this source time.
        case freeze(Time)
    }

    var name: String
    var content: Content
    var source: MediaSource?
    /// Timeline frames.
    var start: Int64
    var frames: Int64
    /// Where the media starts, and how much of it plays (source time).
    var sourceStart = Time.zero
    var sourceDuration = Time.zero
    /// Constant-speed pieces when the clip is retimed; empty at normal speed.
    var segments: [TimeMapSegment] = []
    var reversed = false
    var opacity = 1.0
    /// Linear gain.
    var volume = 1.0
    var enabled = true
    var audioEnabled = true
    var hasSound = false
    var transitionIn: ClipTransition?
    /// The transition sits on a cut between this clip and the one before it.
    var transitionMatched = false

    var end: Int64 { start + frames }
}

nonisolated struct InterchangeTrack {
    var name: String
    var isAudio: Bool
    var clips: [InterchangeClip]
    var isMuted = false
    var isHidden = false
}

nonisolated struct InterchangeMarker {
    var frame: Int64
    var name: String
    var kind: Marker.Kind
    var note: String
}

/// The active timeline, flattened for the NLE writers. `warnings` lists what the formats
/// can't carry (effects, grades, speed ramps in XMEML) so the agent can say so.
nonisolated struct InterchangeTimeline {
    var name: String
    var rate: FrameRate
    var width: Int
    var height: Int
    var sampleRate: Int
    var colorSpace: ColorSpace
    var tracks: [InterchangeTrack] = []
    var markers: [InterchangeMarker] = []
    var frames: Int64
    var warnings: [String] = []

    init(_ project: Project, name: String) {
        self.name = name
        rate = project.frameRate
        width = project.settings.canvas.width
        height = project.settings.canvas.height
        sampleRate = project.settings.audioSampleRate
        colorSpace = project.settings.colorSpace
        frames = rate.frame(at: project.duration)
        var dropped = Set<String>()
        for track in project.tracks {
            var clips: [InterchangeClip] = []
            var previousEnd: Time?
            for clip in track.clips {
                let source = clip.sourceID.flatMap(project.source)
                var item = InterchangeClip(
                    name: clip.name ?? source?.name ?? "Clip", content: .media, source: source, start: rate.frame(at: clip.start),
                    frames: max(1, rate.frame(at: clip.duration)))
                item.enabled = clip.isEnabled && !track.isHidden
                switch clip.content {
                case .media: item.content = .media
                case .image: item.content = .still
                case .freeze(_, let at): item.content = .freeze(at)
                case .color(let c): item.content = .color(c)
                case .title(let t):
                    item.content = .title(t)
                    item.name = clip.name ?? String(t.text.prefix(40))
                }
                if clip.content.usesSourceTime {
                    item.sourceStart = clip.sourceStart
                    item.sourceDuration = clip.sourceDuration
                    item.reversed = clip.retime.reversed
                    if !clip.retime.isIdentity { item.segments = clip.timeMap() }
                    if clip.retime.constantSpeed == nil { dropped.insert("speed ramps") }
                }
                item.opacity = clip.transform.opacity.value(at: .zero)
                item.volume = clip.audio.volume.value(at: .zero) * track.volume
                if clip.transform.opacity.isAnimated || clip.audio.volume.isAnimated { dropped.insert("opacity and volume keyframes") }
                if !clip.effects.isEmpty { dropped.insert("effects and grades") }
                if !clip.transform.isIdentity { dropped.insert("position, scale, rotation and crop") }
                if clip.audio.fadeIn > .zero || clip.audio.fadeOut > .zero { dropped.insert("audio fades") }
                let sound = source.map { $0.kind == .audio || $0.hasAudio } ?? false
                if case .media = clip.content, sound {
                    item.hasSound = true
                    item.audioEnabled = clip.audio.isEnabled && !track.isMuted && clip.isEnabled
                }
                if let t = clip.transitionIn, t.duration > .zero {
                    item.transitionIn = t
                    item.transitionMatched = previousEnd == clip.start
                    if t.kind != .dissolve { dropped.insert("transition styles other than cross dissolve (written as cross dissolves)") }
                }
                if clip.transitionOut != nil { dropped.insert("fades at clip ends") }
                previousEnd = clip.end
                clips.append(item)
            }
            tracks.append(
                InterchangeTrack(
                    name: track.name, isAudio: track.kind == .audio, clips: clips, isMuted: track.isMuted, isHidden: track.isHidden))
        }
        markers = project.markers.map {
            InterchangeMarker(frame: rate.frame(at: $0.time), name: $0.name, kind: $0.kind, note: $0.note ?? "")
        }
        if !project.captions.isEmpty { dropped.insert("captions") }
        if !(project.settings.masterEffects ?? []).isEmpty { dropped.insert("master effects") }
        if !dropped.isEmpty { warnings.append("Not carried over: \(dropped.sorted().joined(separator: ", ")).") }
    }

    var visualTracks: [InterchangeTrack] { tracks.filter { !$0.isAudio } }
    var audioTracks: [InterchangeTrack] { tracks.filter(\.isAudio) }
}

// MARK: - XML building

nonisolated extension XMLElement {
    /// An element with attributes in the order given, text or children.
    static func make(
        _ name: String, _ text: String? = nil, _ attributes: KeyValuePairs<String, String> = [:], _ children: [XMLElement] = []
    ) -> XMLElement {
        let element = XMLElement(name: name)
        for (key, value) in attributes { element.addAttribute(XMLNode.attribute(withName: key, stringValue: value) as! XMLNode) }
        if let text { element.stringValue = text }
        for child in children { element.addChild(child) }
        return element
    }

    @discardableResult
    func add(
        _ name: String, _ text: String? = nil, _ attributes: KeyValuePairs<String, String> = [:], _ children: [XMLElement] = []
    ) -> XMLElement {
        let child = XMLElement.make(name, text, attributes, children)
        addChild(child)
        return child
    }
}

nonisolated enum InterchangeXML {
    static func data(_ root: XMLElement, doctype: String) -> Data {
        let document = XMLDocument(rootElement: root)
        document.version = "1.0"
        document.characterEncoding = "UTF-8"
        let dtd = XMLDTD()
        dtd.name = doctype
        document.dtd = dtd
        return document.xmlData(options: [.nodePrettyPrint])
    }

    /// `file://localhost/Users/me/clip.mov`, percent-encoded.
    static func fileURL(_ path: String) -> String {
        "file://localhost" + (URL(filePath: path).absoluteString.dropFirst("file://".count))
    }
}
