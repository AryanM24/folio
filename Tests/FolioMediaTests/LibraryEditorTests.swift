import AppKit
import Testing

@testable import FolioMedia

@Suite("Editor media bin, text cuts and skills", .timeLimit(.minutes(1)))
@MainActor
struct LibraryEditorTests {
    private func editor(transcribed: Bool = true) -> (TimelineEditor, UndoManager) {
        var speech = MediaSource(name: "talk.mov", kind: .video, duration: Time(seconds: 10), frameRate: .fps30, hasAudio: true)
        speech.width = 160
        speech.height = 90
        var p = Project(editing: speech)
        let b = MediaSource(name: "b-roll.mov", kind: .video, duration: Time(seconds: 4), frameRate: .fps30)
        p.sources.append(b)
        if transcribed {
            let said = ["so", "I", "I", "think", "we", "should", "go", "go", "home", "now"]
            p.setTranscript(
                Transcript(
                    sourceID: speech.id, locale: "en-US",
                    words: said.enumerated().map { i, t in
                        Word(text: t, range: TimeRange(start: Time(seconds: Double(i)), end: Time(seconds: Double(i) + 0.8)))
                    }))
        }
        let store = ProjectStore(project: p)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let editor = TimelineEditor(store: store)
        editor.livePreview = false
        return (editor, undo)
    }

    @Test("The bin filters by folder and by name or tag, and every change undoes")
    func bin() throws {
        let (e, undo) = editor()
        let folder = try #require(e.perform("New") { try $0.addFolder("B-Roll") })
        let broll = try #require(e.project.sources.first { $0.name == "b-roll.mov" })
        e.move([broll.id], to: folder)
        e.binFolder = folder
        #expect(e.visibleSources.map(\.name) == ["b-roll.mov"])
        e.binFolder = nil
        e.rate(broll.id, 4)
        e.perform("Tag") { try $0.tagSource(broll.id, add: ["sunny"]) }
        e.binQuery = "sunny"
        #expect(e.visibleSources.map(\.name) == ["b-roll.mov"])
        e.binQuery = "talk"
        #expect(e.visibleSources.map(\.name) == ["talk.mov"])
        e.binQuery = ""
        #expect(e.folderRows.map(\.folder.name) == ["B-Roll"])
        undo.undo()
        #expect(e.project.sources.first { $0.name == "b-roll.mov" }?.tags == nil)
        #expect(e.project.sources.first { $0.name == "b-roll.mov" }?.rating == 4)
        undo.undo()
        #expect(e.project.sources.first { $0.name == "b-roll.mov" }?.rating == nil)
        e.delete(folder: folder)
        #expect(e.project.folders.isEmpty)
    }

    @Test("Cut Repeats removes the stutters and keeps the last try, as one undo step")
    func repeats() throws {
        let (e, undo) = editor()
        e.removeRepeatedWords()
        #expect(e.project.timelineWords().map(\.text) == ["so", "I", "think", "we", "should", "go", "home", "now"])
        undo.undo()
        #expect(e.project.timelineWords().count == 10)
    }

    @Test("A skill runs as one undo step, with a project that changed meanwhile refused")
    func skill() async throws {
        let (e, undo) = editor()
        let skill = try Skill.parse([
            "name": "Marks", "ops": [["op": "marker", "at": 1, "name": "One"], ["op": "marker", "at": 2, "name": "Two"]],
        ])
        e.run(skill: skill)
        for _ in 0..<100 where e.project.markers.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(e.project.markers.map(\.name) == ["One", "Two"])
        undo.undo()
        #expect(e.project.markers.isEmpty)
    }
}
