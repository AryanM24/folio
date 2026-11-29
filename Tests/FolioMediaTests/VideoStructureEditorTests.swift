import AppKit
import Testing

@testable import FolioMedia

@Suite("Editor structure actions", .timeLimit(.minutes(1)))
@MainActor
struct StructureEditorTests {
    private func editor() throws -> (TimelineEditor, UndoManager) {
        var p = Project()
        var a = MediaSource(name: "a.mov", kind: .video, duration: Time(seconds: 10), frameRate: .fps30, hasAudio: true)
        a.width = 160
        a.height = 90
        p.sources = [a]
        let v2 = p.addTrack(.video)
        try p.append([Clip(source: a, frameRate: .fps30)], track: p.tracks[0].id)
        try p.append([Clip(source: a, frameRate: .fps30)], track: v2)
        let store = ProjectStore(project: p)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let editor = TimelineEditor(store: store)
        editor.livePreview = false
        return (editor, undo)
    }

    @Test("Timelines switch and undo as one step; layouts, range markers and track moves work from the menu")
    func actions() throws {
        let (e, undo) = try editor()
        e.selection = Set(e.project.tracks.flatMap(\.clips).map(\.id))
        e.applyLayout(.split)
        #expect(e.project.tracks.flatMap(\.clips).map(\.transform.position.value.x).sorted() == [-0.25, 0.25])
        e.setRange(from: Time(seconds: 1), to: Time(seconds: 3))
        e.addRangeMarker()
        #expect(e.project.markers.first?.duration == Time(seconds: 2))
        e.newTimeline(copying: true)
        #expect(e.project.timelines.count == 2 && e.project.activeTimelineName.hasSuffix("copy"))
        undo.undo()
        #expect(e.project.timelines.count == 1)
        e.addTrack(.video)
        let added = e.project.tracks[3].id
        e.moveTrack(added, by: -2)
        #expect(e.project.tracks[1].id == added)
        e.selection = Set(e.project.tracks.flatMap(\.clips).map(\.id))
        e.setBlendMode(.screen)
        #expect(e.project.tracks.flatMap(\.clips).allSatisfy { $0.transform.blendMode == .screen })
        #expect(e.project.problems.isEmpty)
    }

    @Test("The frame rate can't change once clips are placed")
    func frameRate() throws {
        let (e, _) = try editor()
        e.setFrameRate(.fps24)
        #expect(e.project.settings.frameRate == .fps30)
        e.setColorSpace(.rec2020HLG)
        #expect(e.project.settings.colorSpace.isHDR)
    }
}
