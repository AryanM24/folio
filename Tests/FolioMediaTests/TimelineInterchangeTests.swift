import AppKit
import FolioKit
import Testing

@testable import FolioMedia

/// V1: two 90-frame clips of a 10 s movie (the second at 2× speed, with a dissolve into it),
/// a title on V2, A1 music, a chapter marker. 29.97 fps.
nonisolated private func timeline() throws -> Project {
    var p = Project()
    p.settings.frameRate = .fps29_97
    let movie = MediaSource(
        name: "talk.mov", path: "/Users/me/My Footage/talk & more.mov", kind: .video, duration: Time(value: 10, timescale: 1),
        frameRate: .fps29_97, hasAudio: true)
    let music = MediaSource(
        name: "bed.m4a", path: "/Users/me/bed.m4a", kind: .audio, duration: Time(value: 30, timescale: 1), hasAudio: true)
    p.sources = [movie, music]
    let rate = p.frameRate
    func f(_ n: Int64) -> Time { rate.time(ofFrame: n) }
    let a = Clip(source: movie, range: TimeRange(start: f(30), duration: f(90)), frameRate: rate)
    let b = Clip(source: movie, range: TimeRange(start: f(150), duration: f(180)), frameRate: rate)
    let ids = try p.append([a, b], track: p.tracks[0].id)
    try p.setSpeed(ids[1], Rational(2))
    _ = try p.setTransition(ClipTransition(kind: .dissolve, duration: Time(value: 1, timescale: 2)), on: ids[1], edge: .start)
    let v2 = p.addTrack(.video, name: "V2")
    let title = Clip(content: .title(Title(text: "Hello <World>")), start: f(60), duration: f(30))
    _ = try p.overwrite([title], at: title.start, track: v2)
    let music1 = Clip(source: music, range: TimeRange(start: .zero, duration: f(120)), frameRate: rate)
    _ = try p.append([music1], track: p.tracks[1].id)
    _ = p.addMarker(at: f(30), name: "Intro", kind: .chapter)
    return p
}

private func parse(_ data: Data) throws -> XMLDocument { try XMLDocument(data: data, options: []) }

private func nodes(_ doc: XMLDocument, _ xpath: String) throws -> [XMLElement] {
    try doc.nodes(forXPath: xpath).compactMap { $0 as? XMLElement }
}

@Suite("NLE interchange")
struct InterchangeTests {
    @Test("XMEML parses back with tracks, clips, in/out, a dissolve, speed, a title and a marker")
    func xmeml() throws {
        let t = InterchangeTimeline(try timeline(), name: "Talk")
        let doc = try parse(XMEMLExport.data(t))
        #expect(doc.rootElement()?.name == "xmeml" && doc.rootElement()?.attribute(forName: "version")?.stringValue == "4")
        #expect(try nodes(doc, "/xmeml/sequence/rate/timebase").first?.stringValue == "30")
        #expect(try nodes(doc, "/xmeml/sequence/rate/ntsc").first?.stringValue == "TRUE")
        let video = try nodes(doc, "/xmeml/sequence/media/video/track")
        #expect(video.count == 2)
        let clips = try nodes(doc, "/xmeml/sequence/media/video/track[1]/clipitem")
        #expect(clips.count == 2)
        // First clip: source 1 s … 4 s of the movie, timeline from 0. 29.97 fps: 1 s = 30 frames.
        let first = clips[0]
        #expect(first.elements(forName: "start").first?.stringValue == "0")
        #expect(first.elements(forName: "in").first?.stringValue == "30")
        #expect(first.elements(forName: "out").first?.stringValue == "120")
        // The second plays 6 s of source in 3 s: a Time Remap at 200 %.
        let remap = try clips[1].nodes(forXPath: "filter/effect[effectid='timeremap']/parameter[parameterid='speed']/value")
        #expect(remap.first?.stringValue == "200")
        // A cross dissolve centred on the cut at frame 90, 15 frames long.
        let transitions = try nodes(doc, "/xmeml/sequence/media/video/track[1]/transitionitem")
        #expect(transitions.count == 1)
        #expect(transitions[0].elements(forName: "alignment").first?.stringValue == "center")
        #expect(transitions[0].elements(forName: "start").first?.stringValue == "83")
        #expect(transitions[0].elements(forName: "end").first?.stringValue == "98")
        // The file is written once, then referenced; the path is a percent-encoded URL.
        let files = try nodes(doc, "//file[@id='file-1']")
        #expect(files.count == 4 && files.filter { $0.childCount > 0 }.count == 1)
        #expect(
            try files.first { $0.childCount > 0 }?.nodes(forXPath: "pathurl").first?.stringValue
                == "file://localhost/Users/me/My%20Footage/talk%20&%20more.mov")
        // Title text survives escaping; the marker is on the sequence.
        #expect(try nodes(doc, "//generatoritem//parameter[parameterid='str']/value").first?.stringValue == "Hello <World>")
        #expect(try nodes(doc, "/xmeml/sequence/marker/name").first?.stringValue == "Intro")
        // Sound: music on its own audio track, and the movie's sound beside V1.
        #expect(try nodes(doc, "/xmeml/sequence/media/audio/track").count == 2)
    }

    @Test("FCPXML has the frame duration as a rational, a spine with a gap and a transition, and lanes")
    func fcpxml() throws {
        for version in InterchangeFormat.fcpxmlVersions {
            let doc = try parse(FCPXMLExport.data(InterchangeTimeline(try timeline(), name: "Talk"), version: version))
            #expect(doc.rootElement()?.attribute(forName: "version")?.stringValue == version)
            #expect(try nodes(doc, "/fcpxml/resources/format").first?.attribute(forName: "frameDuration")?.stringValue == "1001/30000s")
        }
        let doc = try parse(FCPXMLExport.data(InterchangeTimeline(try timeline(), name: "Talk"), version: "1.13"))
        let format = try #require(try nodes(doc, "/fcpxml/resources/format").first)
        #expect(
            format.attribute(forName: "width")?.stringValue == "1920"
                && format.attribute(forName: "name")?.stringValue == "FFVideoFormat1080p2997")
        let frame = Rational(1001, 30000)
        /// A time attribute as a rational of seconds.
        func seconds(_ text: String?) throws -> Rational {
            let body = try #require(text).dropLast()
            let parts = body.split(separator: "/").compactMap { Int64($0) }
            return Rational(parts[0], parts.count > 1 ? parts[1] : 1)
        }
        // Every spine time is a whole number of frames.
        for element in try nodes(doc, "//spine//*[@offset or @duration]") {
            for key in ["offset", "duration"] {
                guard let text = element.attribute(forName: key)?.stringValue else { continue }
                let value = try seconds(text)
                let frames = Int128(value.numerator) * Int128(frame.denominator)
                #expect(frames % (Int128(value.denominator) * Int128(frame.numerator)) == 0, "\(key) \(text)")
            }
        }
        let spine = try #require(try nodes(doc, "//spine").first)
        #expect(spine.elements(forName: "asset-clip").count == 2)
        #expect(spine.elements(forName: "transition").count == 1)
        // The title waits on lane 1 inside the first clip's gap-free time; the music on lane -1.
        #expect(try nodes(doc, "//spine//title[@lane='1']").count == 1)
        #expect(try nodes(doc, "//spine//asset-clip[@lane='-1']").count == 1)
        // The 2× clip has a time map from 6 s of source over its 3 s.
        let points = try nodes(doc, "//spine/asset-clip[2]/timeMap/timept")
        #expect(points.count == 2)
        let span =
            try seconds(points[1].attribute(forName: "value")?.stringValue).doubleValue
            - seconds(points[0].attribute(forName: "value")?.stringValue).doubleValue
        #expect(abs(span - 180 * 1001.0 / 30000) < 1e-9)
        #expect(try nodes(doc, "//chapter-marker").first?.attribute(forName: "value")?.stringValue == "Intro")
        #expect(
            try nodes(doc, "/fcpxml/resources/asset/media-rep").first?.attribute(forName: "src")?.stringValue
                == "file:///Users/me/My%20Footage/talk%20&%20more.mov")
    }

    @Test("A gap on the primary track becomes a gap element, and a 25 fps project says 1/25s")
    func gapsAndFrameRate() throws {
        var p = Project()
        p.settings.frameRate = .fps25
        let rate = p.frameRate
        let movie = MediaSource(
            name: "a.mov", path: "/tmp/a.mov", kind: .video, duration: Time(value: 5, timescale: 1), frameRate: rate, hasAudio: false)
        p.sources = [movie]
        let clip = Clip(source: movie, range: TimeRange(start: .zero, duration: Time(value: 2, timescale: 1)), frameRate: rate)
        _ = try p.overwrite([clip], at: Time(value: 1, timescale: 1), track: p.tracks[0].id)
        let doc = try parse(FCPXMLExport.data(InterchangeTimeline(p, name: "Gap"), version: "1.10"))
        #expect(try nodes(doc, "/fcpxml/resources/format").first?.attribute(forName: "frameDuration")?.stringValue == "1/25s")
        let gaps = try nodes(doc, "//spine/gap")
        #expect(
            gaps.count == 1 && gaps[0].attribute(forName: "duration")?.stringValue == "1s"
                && gaps[0].attribute(forName: "offset")?.stringValue == "0s")
        let xmeml = try parse(XMEMLExport.data(InterchangeTimeline(p, name: "Gap")))
        #expect(try nodes(xmeml, "//clipitem/start").first?.stringValue == "25")
        #expect(try nodes(xmeml, "//clipitem/end").first?.stringValue == "75")
    }

    @Test("The agent writes the file next to the project, never over another, and rejects bad versions")
    func agent() async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = folder.appending(path: "Talk.folio-video")
        try ProjectFile.encode(try timeline()).write(to: project)
        let info =
            try JSONSerialization.jsonObject(
                with: try await VideoAgent.exportInterchange(project, to: nil, request: Data(#"{"format":"fcpxml","version":"1.14"}"#.utf8))
            ) as? [String: Any]
        let path = try #require(info?["path"] as? String)
        #expect(path.hasSuffix("Talk.fcpxml") && info?["version"] as? String == "1.14")
        #expect((info?["warnings"] as? [String])?.contains { $0.contains("missing") } == true)  // the sources are made up
        #expect(try parse(try Data(contentsOf: URL(filePath: path))).rootElement()?.name == "fcpxml")
        let again =
            try JSONSerialization.jsonObject(
                with: try await VideoAgent.exportInterchange(project, to: nil, request: Data(#"{"format":"xmeml"}"#.utf8)))
            as? [String: Any]
        #expect((again?["path"] as? String)?.hasSuffix("Talk.xml") == true)
        await #expect(throws: FolioError.self) {
            _ = try await VideoAgent.exportInterchange(project, to: URL(filePath: path), request: Data(#"{"format":"fcpxml"}"#.utf8))
        }
        await #expect(throws: FolioError.self) {
            _ = try await VideoAgent.exportInterchange(project, to: nil, request: Data(#"{"format":"fcpxml","version":"1.9"}"#.utf8))
        }
    }
}
