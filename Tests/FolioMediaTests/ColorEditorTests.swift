import AppKit
import Testing

@testable import FolioMedia

/// The editor's colour, mask and caption controls: the same edits the ops make, undoable.
@MainActor
struct ColorEditorTests {
    private func editor() throws -> (TimelineEditor, UndoManager) {
        var p = Project()
        var a = MediaSource(name: "a.mov", kind: .video, duration: Time(seconds: 10), frameRate: .fps30, hasAudio: false)
        a.width = 160
        a.height = 90
        p.sources = [a]
        try p.append([Clip(source: a, frameRate: .fps30)], track: p.tracks[0].id)
        let store = ProjectStore(project: p)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let editor = TimelineEditor(store: store)
        editor.livePreview = false
        editor.selection = [p.tracks[0].clips[0].id]
        return (editor, undo)
    }

    @Test("Hue curve edits add a grade, clear back to nothing, and undo")
    func hueCurves() throws {
        let (e, undo) = try editor()
        e.setHueCurve(\.hueVsSat, [CurvePoint(x: 0.1, y: 0.9)])
        #expect(e.hueCurvePoints(\.hueVsSat).count == 1)
        #expect(e.inspectedGrade.hueCurves != nil)
        e.setHueCurve(\.hueVsSat, [])
        #expect(e.inspectedGrade.hueCurves == nil)
        undo.undo()
        #expect(e.hueCurvePoints(\.hueVsSat).count == 1)
    }

    @Test("Masks are added, moved with keyframes, tied to an effect and removed with their links")
    func masks() throws {
        let (e, _) = try editor()
        e.addEffect(.stylize(StyleEffect(.invert)))
        e.addMask(.ellipse)
        let clip = try #require(e.inspectedClip)
        let mask = try #require(clip.masks?.first)
        e.changeMask(mask.id, "Move Mask") { m, at in m.rect.set(Rect(x: 0.5, y: 0.5, width: 0.2, height: 0.2), at: at) }
        #expect(e.inspectedClip?.masks?[0].rect.isAnimated == true)
        e.toggleEffectMask(clip.effects[0].id, mask.id)
        #expect(e.inspectedClip?.effects[0].maskIDs == [mask.id])
        #expect(e.inspectedClip?.masks?[0].target == .effects)
        e.changeStyle(clip.effects[0].id, "Change Amount") { $0.amount = 0.25 }
        guard case .stylize(let s)? = e.inspectedClip?.effects[0].kind else { Issue.record("not stylize"); return }
        #expect(s.amount == 0.25)
        e.removeMask(mask.id)
        #expect(e.inspectedClip?.masks == nil && e.inspectedClip?.effects[0].maskIDs == nil)
        for _ in 0..<20 { e.addMask(.rectangle) }
        #expect(e.inspectedClip?.masks?.count == VideoOps.maxMasksPerClip)
    }

    @Test("A caption look applies to the track")
    func captionLook() throws {
        let (e, _) = try editor()
        e.perform("Captions") { $0.captions = [CaptionTrack()] }
        e.applyCaptionPreset(.karaoke)
        #expect(e.project.captions[0].style.preset == "karaoke" && e.project.captions[0].style.highlightSpoken == true)
        #expect(e.project.captions[0].style.preset.flatMap(CaptionPreset.init(rawValue:)) == .karaoke)
    }
}
