import AVFoundation
import FolioKit

/// “Edit in Timeline” from the media viewer: a new project holding the open file, cut to
/// the selection, with the viewer’s rotation, flips, speed and mute carried over.
nonisolated enum TimelineHandoff {
    static func project(for source: MediaSource, range: TimeRange?, edits: MediaEdits) -> Project {
        var p = Project(editing: source, range: range)
        let lane = source.kind == .audio ? 1 : 0
        guard let id = p.tracks[lane].clips.first?.id else { return p }
        if edits.speed != 1 { try? p.setSpeed(id, Rational(approximating: edits.speed)) }
        guard let (t, i) = p.location(of: id) else { return p }
        if edits.quarterTurns % 2 == 1 {
            p.settings.canvas = CanvasSize(width: p.settings.canvas.height, height: p.settings.canvas.width)
        }
        if edits.quarterTurns != 0 { p.tracks[t].clips[i].transform.rotation.setConstant(Double(edits.quarterTurns * 90)) }
        p.tracks[t].clips[i].transform.flipHorizontal = edits.flipHorizontal
        p.tracks[t].clips[i].transform.flipVertical = edits.flipVertical
        if edits.removeAudio { p.tracks[t].clips[i].audio.isEnabled = false }
        return p
    }
}

extension MediaController {
    /// Reads the file’s headers, then asks the window to open the project (`openProject`).
    func editInTimeline() {
        let range = selection.flatMap { TimeRange($0) }
        let edits = edits
        Task {
            do {
                let source = try await MediaImport.source(for: url)
                openProject?(TimelineHandoff.project(for: source, range: range, edits: edits))
            } catch {
                Alert.show(error, title: "Couldn’t open “\(url.lastPathComponent)” in the timeline", window: playerView?.window)
            }
        }
    }
}
