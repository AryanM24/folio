import AVFoundation
import AppKit
import FolioConvert
import Testing

@testable import FolioMedia

/// V1: three butted 2 s colour clips; A1 empty; at 30 fps.
nonisolated private func sample() throws -> Project {
    var p = Project()
    let second = Time(value: 1, timescale: 1)
    let clips = [RGBA.black, RGBA.white, RGBA.green].map { Clip(content: .color($0), duration: second * 2) }
    try p.append(clips, track: p.tracks[0].id)
    return p
}

nonisolated private func words(_ texts: [String], from start: Double = 0, step: Double = 0.5) -> [TimelineWord] {
    texts.enumerated().map { i, text in
        let range = TimeRange(start: Time(seconds: start + Double(i) * step), duration: Time(seconds: step * 0.8))
        return TimelineWord(text: text, range: range, source: SourceID(), sourceRange: range)
    }
}

@Suite("Timeline view logic")
struct TimelineLayoutTests {
    @Test func zoomMapsTimeToPointsAndBack() {
        let scale = TimelineScale(pointsPerSecond: 100)
        #expect(scale.x(Time(value: 3, timescale: 2)) == 150)
        #expect(scale.time(atX: 150, rate: .fps30) == Time(value: 3, timescale: 2))
        // Off-frame points snap to the grid, and nothing is before zero.
        #expect(FrameRate.fps30.isOnFrame(scale.time(atX: 101.7, rate: .fps30)))
        #expect(scale.time(atX: -40, rate: .fps30) == .zero)
        #expect(TimelineScale(pointsPerSecond: 1e9).pointsPerSecond == TimelineScale.range.upperBound)
        #expect(scale.zoomed(by: 2).pointsPerSecond == 200)
    }

    @Test func fitShowsTheWholeProjectAndTicksStayReadable() {
        let fit = TimelineScale.fitting(Time(value: 60, timescale: 1), width: 630)
        #expect(abs(fit.x(Time(value: 60, timescale: 1)) - 600) < 1)
        for pps in [5.0, 60, 400, 2000] {
            #expect(TimelineScale(pointsPerSecond: pps).tickStep() * pps >= 70)
        }
    }

    @Test func lanesStackTopLayerFirstThenAudioThenCaptions() throws {
        var p = try sample()
        let v2 = p.addTrack(.video)
        p.captions = [CaptionTrack()]
        let lanes = TimelineLayout.lanes(for: p)
        #expect(lanes.map(\.content) == [.track(p.trackIndex(v2)!), .track(0), .track(1), .captions(0)])
        #expect(lanes[0].y == TimelineMetrics.rulerHeight + TimelineMetrics.laneGap)
        #expect(lanes[2].height == TimelineMetrics.audioLane)
        #expect(zip(lanes, lanes.dropFirst()).allSatisfy { $0.y + $0.height < $1.y })
    }

    @Test func hitTestingFindsBodiesEdgesRulerAndMarkers() throws {
        var p = try sample()
        _ = p.addMarker(at: Time(value: 5, timescale: 1))
        let lanes = TimelineLayout.lanes(for: p)
        let scale = TimelineScale(pointsPerSecond: 50)
        let y = lanes[0].y + 10
        let clips = p.tracks[0].clips
        #expect(TimelineHit.at(CGPoint(x: 50, y: y), project: p, lanes: lanes, scale: scale) == .clip(clips[0].id, track: 0, zone: .body))
        #expect(TimelineHit.at(CGPoint(x: 98, y: y), project: p, lanes: lanes, scale: scale) == .clip(clips[0].id, track: 0, zone: .end))
        #expect(TimelineHit.at(CGPoint(x: 103, y: y), project: p, lanes: lanes, scale: scale) == .clip(clips[1].id, track: 0, zone: .start))
        #expect(TimelineHit.at(CGPoint(x: 400, y: y), project: p, lanes: lanes, scale: scale) == .empty(track: 0))
        #expect(TimelineHit.at(CGPoint(x: 252, y: 10), project: p, lanes: lanes, scale: scale) == .marker(p.markers[0].id))
        #expect(TimelineHit.at(CGPoint(x: 20, y: 10), project: p, lanes: lanes, scale: scale) == .ruler)
    }

    @Test func snappingPullsTheNearestEdgeWithinTolerance() throws {
        let p = try sample()
        let targets = Snapping.targets(in: p, playhead: Time(value: 7, timescale: 2))
        #expect(targets.contains(Time(value: 2, timescale: 1)) && targets.contains(Time(value: 7, timescale: 2)))
        let tolerance = Time(value: 1, timescale: 10)
        #expect(Snapping.snap(Time(seconds: 2.05), to: targets, tolerance: tolerance) == Time(value: 2, timescale: 1))
        #expect(Snapping.snap(Time(seconds: 2.5), to: targets, tolerance: tolerance) == nil)
        // Of a span’s two edges, the one nearer a target (1.97 → 2) decides the shift.
        let shift = Snapping.adjustment(for: [Time(seconds: 1.97), Time(seconds: 3.42)], targets: targets, tolerance: tolerance)
        #expect(shift.map { abs($0.seconds - 0.03) < 1e-6 } == true)
    }

    @Test func keyMap() {
        func key(_ c: String, _ code: UInt16 = 0, _ m: NSEvent.ModifierFlags = []) -> TimelineKey? {
            TimelineKey.action(characters: c, keyCode: code, modifiers: m)
        }
        #expect(key("b") == .tool(.blade))
        #expect(key("T", 0, .shift) == .tool(.trim))
        #expect(key(" ") == .player(.playPause))
        #expect(key("l") == .player(.shuttle(.forward)))
        #expect(key("n") == .toggleSnapping)
        #expect(key("m") == .addMarker)
        #expect(key("", 51) == .rippleDelete)
        #expect(key("", 51, .shift) == .lift)
        #expect(key("", 53) == .deselect)
        #expect(key("b", 0, .command) == nil)
    }

    @Test func dragsPickTheRightEdit() throws {
        let p = try sample()
        let ids = p.tracks[0].clips.map(\.id)
        func decide(_ tool: EditTool, _ zone: TimelineHit.Zone, _ i: Int, option: Bool = false) -> DragEdit? {
            DragEdit.decide(tool: tool, hit: .clip(ids[i], track: 0, zone: zone), project: p, selection: [ids[0], ids[1]], option: option)
        }
        #expect(decide(.arrow, .body, 1) == .move([ids[0], ids[1]]))
        #expect(decide(.arrow, .body, 2) == .move([ids[2]]))
        #expect(decide(.arrow, .end, 0) == .trim(ids[0], .end, ripple: true))
        #expect(decide(.trim, .end, 0) == .roll(left: ids[0]))
        #expect(decide(.trim, .start, 1) == .roll(left: ids[0]))
        #expect(decide(.trim, .end, 2) == .trim(ids[2], .end, ripple: false))
        #expect(decide(.trim, .body, 1) == .slip(ids[1]))
        #expect(decide(.trim, .body, 1, option: true) == .slide(ids[1]))
        #expect(decide(.blade, .body, 1) == nil)
        #expect(DragEdit.decide(tool: .arrow, hit: .ruler, project: p, selection: [], option: false) == .scrub)
    }

    @Test func dragsApplyFromTheStartStateFrameExactly() throws {
        var p = try sample()
        let ids = p.tracks[0].clips.map(\.id)
        let second = Time(value: 1, timescale: 1)
        let back = Time.zero - second
        let trimmed = try DragEdit.trim(ids[0], .end, ripple: true).apply(to: p, delta: back, trackDelta: 0)
        #expect(trimmed.tracks[0].clips[0].duration == second)
        #expect(trimmed.tracks[0].clips[1].start == second)
        let rolled = try DragEdit.roll(left: ids[0]).apply(to: p, delta: back, trackDelta: 0)
        #expect(rolled.duration == p.duration)
        #expect(rolled.tracks[0].clips[1].duration == second * 3)
        _ = p.addTrack(.video)
        let moved = try DragEdit.move([ids[2]]).apply(to: p, delta: second, trackDelta: 2)
        #expect(moved.tracks[2].clips.first?.start == second * 5)
        #expect(moved.problems.isEmpty)
        #expect(DragEdit.move([ids[2]]).snappingEdges(in: p, delta: second) == [second * 5, second * 7])
    }

    @Test func timecodes() {
        #expect(Timecode.string(Time(value: 3725, timescale: 1) + FrameRate.fps30.time(ofFrame: 12), rate: .fps30) == "1:02:05:12")
        #expect(Timecode.ruler(65, step: 5) == "1:05")
        #expect(Timecode.ruler(2.5, step: 0.5) == "0:02.50")
    }
}

@Suite("Text-based editing")
struct TranscriptEditingTests {
    @Test func adjacentWordsBecomeOneCut() {
        let w = words(["so", "um", "this", "is", "it"])
        let ranges = TranscriptEditing.ranges(of: w, selected: [1, 2, 4])
        #expect(ranges.count == 2)
        #expect(ranges[0] == TimeRange(start: w[1].range.start, end: w[2].range.end))
        #expect(ranges[1] == w[4].range)
        #expect(TranscriptEditing.ranges(of: w, selected: [9]).isEmpty)
    }

    @Test func sourceTimesMapIntoAClip() {
        let source = MediaSource(name: "a.mov", kind: .video, duration: Time(value: 20, timescale: 1), frameRate: .fps30, hasAudio: true)
        let range = TimeRange(start: Time(value: 10, timescale: 1), duration: Time(value: 4, timescale: 1))
        var clip = Clip(source: source, range: range, frameRate: .fps30)
        clip.start = Time(value: 2, timescale: 1)
        let times = TranscriptEditing.timelineTimes(
            [Time(value: 5, timescale: 1), Time(value: 11, timescale: 1), Time(value: 10, timescale: 1)], in: clip)
        // 11 s of source plays 1 s into the clip; 10 s is its first frame (not a cut); 5 s isn’t in it.
        #expect(times == [Time(value: 3, timescale: 1)])
    }
}

@Suite("Export options")
struct ExportOptionsTests {
    private let hd = CGSize(width: 1920, height: 1080)

    @Test func verticalPresetReshapesTheExportNotTheProject() throws {
        var options = ExportOptions()
        options.target = .preset(.vertical)
        var project = try sample()
        project.captions = [CaptionTrack()]
        _ = project.addMarker(at: .zero, kind: .chapter)
        let prepared = options.prepared(project)
        #expect(prepared.settings.canvas == CanvasSize(width: 1080, height: 1920))
        #expect(project.settings.canvas == CanvasSize(width: 1920, height: 1080))
        #expect(prepared.captions[0].burnIn)
        options.captions = .soft
        options.chapters = false
        #expect(options.prepared(project).captions[0].burnIn == false)
        #expect(options.prepared(project).chapters.isEmpty)
        guard case .encode(let settings) = options.job(renderSize: CGSize(width: 1080, height: 1920)) else {
            Issue.record("not an encode")
            return
        }
        #expect(settings.video?.width == 1080 && settings.video?.height == 1920)
    }

    @Test func compressToSizeSetsTheBudget() {
        var options = ExportOptions()
        options.compressToSize = true
        options.megabytes = 8
        guard case .encode(let s) = options.job(renderSize: hd) else {
            Issue.record("not an encode")
            return
        }
        #expect(s.maxBytes == 8_000_000)
        options.target = .preset(.proResMaster)
        #expect(options.canCompress == false)
        #expect(options.job(renderSize: hd) == .preset(.proRes))
    }

    @Test func customSettings() {
        var options = ExportOptions()
        options.target = .custom
        options.codec = .h264
        options.height = 720
        options.maxFrameRate = 30
        guard case .encode(let s) = options.job(renderSize: hd) else {
            Issue.record("not an encode")
            return
        }
        #expect(s.video?.width == 1280 && s.video?.height == 720 && s.video?.maxFrameRate == 30)
        #expect(s.fileType == .mp4)
        options.codec = .proRes422
        options.compressToSize = true
        guard case .encode(let master) = options.job(renderSize: hd) else {
            Issue.record("not an encode")
            return
        }
        #expect(master.fileType == .mov && master.maxBytes == nil && master.audio == .pcm)
    }
}

@Suite("Editor actions", .timeLimit(.minutes(1)))
@MainActor
struct TimelineEditorTests {
    private func editor(_ project: Project) -> (TimelineEditor, UndoManager) {
        let store = ProjectStore(project: project)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let editor = TimelineEditor(store: store)
        editor.livePreview = false
        return (editor, undo)
    }

    private func talk() throws -> (Project, MediaSource) {
        var p = Project()
        let source = MediaSource(name: "talk.mov", kind: .video, duration: Time(value: 10, timescale: 1), frameRate: .fps30, hasAudio: true)
        p.sources = [source]
        try p.append([Clip(source: source, frameRate: .fps30)], track: p.tracks[0].id)
        return (p, source)
    }

    @Test func dropFromTheBinInsertsAtTheTimeOnASuitableTrack() throws {
        let (p, source) = try talk()
        let (e, undoManager) = editor(p)
        let music = MediaSource(name: "music.m4a", kind: .audio, duration: Time(value: 4, timescale: 1))
        let two = Time(value: 2, timescale: 1)
        e.place([source], at: two, track: 0)
        #expect(e.project.tracks[0].clips.map(\.start) == [.zero, two, two + Time(value: 10, timescale: 1)])
        // Sound dropped on a video lane goes to an audio track instead, and joins the bin.
        e.place([music], adding: [music], at: two, track: 0)
        let audio = try #require(e.project.tracks.first { $0.kind == .audio })
        #expect(audio.clips.map(\.start) == [two])
        #expect(e.project.sources.map(\.id) == [source.id, music.id])
        undoManager.undo()
        #expect(e.project.sources.count == 1)
    }

    @Test func splitDeleteAndUndo() throws {
        let (e, undo) = editor(try sample())
        let original = e.project
        e.seek(to: Time(value: 3, timescale: 1))
        e.splitAtPlayhead()
        #expect(e.project.tracks[0].clips.count == 4)
        e.selection = [e.project.tracks[0].clips[1].id]
        e.rippleDelete()
        #expect(e.selection.isEmpty)
        #expect(e.project.duration == Time(value: 5, timescale: 1))
        undo.undo()
        undo.undo()
        #expect(e.project == original)
        undo.redo()
        #expect(e.project.tracks[0].clips.count == 4)
    }

    @Test func reorderOnTheStoryline() throws {
        let p = try sample()
        let ids = p.tracks[0].clips.map(\.id)
        let moved = try DragEdit.move([ids[2]]).apply(to: p, delta: Time(value: -4, timescale: 1), trackDelta: 0)
        #expect(moved.tracks[0].clips.map(\.id) == [ids[2], ids[0], ids[1]])
        #expect(moved.duration == p.duration)
    }

    @Test func trimToPlayheadRipplesThePrimaryStoryline() throws {
        let (e, _) = editor(try sample())
        e.seek(to: Time(value: 1, timescale: 1))
        e.trimToPlayhead(.end)
        #expect(e.project.tracks[0].clips[0].duration == Time(value: 1, timescale: 1))
        #expect(e.project.duration == Time(value: 5, timescale: 1))
    }

    @Test func titlesMarkersAndTransitions() throws {
        let (e, _) = editor(try sample())
        e.seek(to: Time(value: 1, timescale: 1))
        e.addTitle("Hello")
        let titles = try #require(e.project.tracks.first { $0.kind == .title })
        #expect(titles.clips.first?.start == Time(value: 1, timescale: 1))
        #expect(e.selection == [titles.clips[0].id] && e.inspectorTab == .text)
        e.addMarker()
        e.addMarker(kind: .chapter)
        #expect(e.project.markers.map(\.name) == ["Marker 1", "Chapter 1"])
        e.selection = [e.project.tracks[0].clips[1].id]
        e.addTransition(.dissolve)
        #expect(e.project.tracks[0].clips[1].transitionIn?.kind == .dissolve)
    }

    @Test func deletingWordsCutsTheVideo() throws {
        let (base, source) = try talk()
        var p = base
        let spoken = words(["one", "um", "two", "three"], from: 1, step: 1)
        p.setTranscript(Transcript(sourceID: source.id, locale: "en-US", words: spoken.map { Word(text: $0.text, range: $0.range) }))
        let (e, _) = editor(p)
        e.removeFillerWords()
        #expect(e.project.timelineWords().map(\.text) == ["one", "two", "three"])
        let shorter = e.project.duration
        #expect(shorter < Time(value: 10, timescale: 1))
        e.deleteWords([1])
        #expect(e.project.timelineWords().map(\.text) == ["one", "three"])
        #expect(e.project.duration < shorter)
        #expect(e.project.problems.isEmpty)
    }

    @Test func autoCaptionsLayCuesOverTheTimeline() throws {
        let (p, source) = try talk()
        let (e, _) = editor(p)
        let spoken = words(["Hello", "there", "world.", "Again"], from: 0, step: 0.4)
        e.applyCaptions([Transcript(sourceID: source.id, locale: "en-US", words: spoken.map { Word(text: $0.text, range: $0.range) })])
        #expect(e.project.captions.count == 1)
        #expect(e.project.resolvedCues(e.project.captions[0]).isEmpty == false)
        #expect(e.inspectorTab == .captions)
        // Running it again replaces the automatic cues instead of doubling them.
        let count = e.project.captions[0].cues.count
        e.applyCaptions(e.project.transcripts)
        #expect(e.project.captions[0].cues.count == count)
    }

    @Test func inspectorBindingsEditTheSelectedClipAndKeyframes() throws {
        let (e, undo) = editor(try sample())
        let id = e.project.tracks[0].clips[0].id
        e.selection = [id]
        e.color("Adjust Exposure", \.exposure).wrappedValue = 1
        #expect(e.colorAdjustments.exposure == 1)
        e.seek(to: Time(value: 1, timescale: 1))
        e.toggleKeyframe(\.transform.opacity)
        #expect(e.hasKeyframe(\.transform.opacity))
        e.seek(to: .zero)
        e.keyframed("Change Opacity", \.transform.opacity, default: 1).wrappedValue = 0
        #expect(e.project.clip(id)?.transform.opacity.value(at: Time(value: 1, timescale: 2)) == 0.5)
        undo.undo()
        #expect(e.project.clip(id)?.transform.opacity.value(at: .zero) == 1)
    }

    @Test func errorsLeaveTheProjectAlone() throws {
        var p = try sample()
        p.tracks[0].isLocked = true
        let (e, _) = editor(p)
        e.seek(to: Time(value: 1, timescale: 1))
        e.selection = [p.tracks[0].clips[0].id]
        e.splitAtPlayhead()
        #expect(e.project == p)
        #expect(e.lastError?.contains("locked") == true)
    }

    @Test func recordingWaitsForCapture() throws {
        let (e, _) = editor(try sample())
        var asked: (RecordingKind, Time)?
        e.onRecord = { asked = ($0, $1) }
        e.seek(to: Time(value: 2, timescale: 1))
        e.record(.screen)
        #expect(asked?.0 == .screen && asked?.1 == Time(value: 2, timescale: 1))
    }
}

@Suite("Media import and hand-off", .timeLimit(.minutes(1)))
struct MediaImportTests {
    @Test func nearestFrameRates() {
        #expect(MediaImport.frameRate(nearest: 29.97) == .fps29_97)
        #expect(MediaImport.frameRate(nearest: 23.976) == .fps23_976)
        #expect(MediaImport.frameRate(nearest: 12) == FrameRate(12))
        #expect(MediaImport.frameRate(nearest: 0) == nil)
    }

    @Test func importReadsHeaders() async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await TestMedia.video(in: folder, seconds: 1, fps: 30, width: 128, height: 64)
        let source = try await MediaImport.source(for: url)
        #expect(source.kind == .video && source.frameRate == .fps30)
        #expect(source.width == 128 && source.height == 64 && source.hasAudio == false)
        #expect(source.duration.map { abs($0.seconds - 1) < 0.05 } == true)
    }

    @Test func editInTimelineCarriesTheViewerEdits() {
        var source = MediaSource(name: "a.mov", kind: .video, duration: Time(value: 10, timescale: 1), frameRate: .fps30, hasAudio: true)
        source.width = 1920
        source.height = 1080
        var edits = MediaEdits()
        edits.speed = 2
        edits.quarterTurns = 1
        edits.removeAudio = true
        let range = TimeRange(start: Time(value: 2, timescale: 1), duration: Time(value: 4, timescale: 1))
        let p = TimelineHandoff.project(for: source, range: range, edits: edits)
        let clip = p.tracks[0].clips[0]
        #expect(clip.duration == Time(value: 2, timescale: 1))
        #expect(clip.sourceStart == Time(value: 2, timescale: 1))
        #expect(clip.transform.rotation.value == 90 && clip.audio.isEnabled == false)
        #expect(p.settings.canvas == CanvasSize(width: 1080, height: 1920))
        #expect(p.problems.isEmpty)
    }
}
