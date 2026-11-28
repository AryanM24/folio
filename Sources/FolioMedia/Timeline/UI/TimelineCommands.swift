public import SwiftUI

/// The Timeline and Tools menus for video projects. Mount once on the app:
/// `.commands { TimelineCommands() }`.
///
/// Plain keys (Space, J/K/L, ←/→, B, A, T, N, M, ⌫) are handled by the timeline itself so
/// they never steal typing from other editors; the titles show them so the menu bar still
/// documents every shortcut, as `MediaCommands` does.
public struct TimelineCommands: Commands {
    @FocusedValue(\.timelineEditor) private var editor

    public init() {}

    public var body: some Commands {
        CommandMenu("Timeline") { timeline.disabled(editor == nil) }
        CommandMenu("Tools") { tools.disabled(editor == nil) }
    }

    @ViewBuilder private var timeline: some View {
        Button("Play/Pause (Space)") { editor?.togglePlay() }
        Button("Play Backward (J)") { editor?.shuttle(.reverse) }
        Button("Stop (K)") { editor?.shuttle(.pause) }
        Button("Play Forward (L)") { editor?.shuttle(.forward) }
        Button("Next Frame (→)") { editor?.step(by: 1) }
        Button("Previous Frame (←)") { editor?.step(by: -1) }
        Divider()
        Picker("Tool", selection: Binding(get: { editor?.tool ?? .arrow }, set: { editor?.tool = $0 })) {
            ForEach(EditTool.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Toggle("Snapping (N)", isOn: Binding(get: { editor?.snapping ?? true }, set: { editor?.snapping = $0 }))
        Divider()
        Button("Split at Playhead") { editor?.splitAtPlayhead() }
            .keyboardShortcut("b")
        Button("Delete (⌫)") { editor?.rippleDelete() }
        Button("Lift, Leave Gap (⇧⌫)") { editor?.lift() }
        Button("Trim Start to Playhead") { editor?.trimToPlayhead(.start) }
            .keyboardShortcut("[", modifiers: .option)
        Button("Trim End to Playhead") { editor?.trimToPlayhead(.end) }
            .keyboardShortcut("]", modifiers: .option)
        Button("Duplicate") { editor?.duplicateSelection() }
            .keyboardShortcut("d")
        Divider()
        Button("Add Marker (M)") { editor?.addMarker() }
        Button("Add Chapter Marker") { editor?.addMarker(kind: .chapter) }
            .keyboardShortcut("m", modifiers: .option)
        Button("Add Title") { editor?.addTitle() }
            .keyboardShortcut("t", modifiers: [.control])
        Button("Add Cross Dissolve") { editor?.addTransition(.dissolve) }
            .keyboardShortcut("t")
        Divider()
        Button("Freeze Frame") { editor?.freezeFrame() }
            .keyboardShortcut("f", modifiers: .option)
        Menu("Retime") {
            ForEach([0.25, 0.5, 1, 1.5, 2, 4], id: \.self) { s in
                Button("\(TimelineCanvas.speed(Rational(approximating: s)))×") { editor?.setSpeed(Rational(approximating: s)) }
            }
        }
        Button("Detach Audio") { editor?.detachAudio() }
            .keyboardShortcut("s", modifiers: [.control, .shift])
        Divider()
        Button("Zoom In") { editor?.zoom(by: 1.5) }
            .keyboardShortcut("=")
        Button("Zoom Out") { editor?.zoom(by: 1 / 1.5) }
            .keyboardShortcut("-")
        Button("Zoom to Fit") { editor?.zoomToFit() }
            .keyboardShortcut("z", modifiers: .shift)
        Divider()
        Button("Import Media…") { editor?.chooseMedia() }
            .keyboardShortcut("i")
        Menu("Record") {
            // Capture ships in a later update; it sets `TimelineEditor.onRecord`.
            ForEach(RecordingKind.allCases, id: \.self) { kind in
                Button(kind.title) { editor?.record(kind) }
                    .disabled(editor?.onRecord == nil)
            }
            if editor?.onRecord == nil {
                Divider()
                Text("Recording is coming in a later update")
            }
        }
        Button("Export…") { editor?.showsExport = true }
            .keyboardShortcut("e", modifiers: [.command, .shift])
    }

    @ViewBuilder private var tools: some View {
        Button("Auto Captions") { editor?.autoCaptions() }
        Button("Transcribe") { editor?.transcribe() }
        Button("Remove Silences") { editor?.removeSilences() }
        Button("Remove Filler Words") { editor?.removeFillerWords() }
            .disabled(editor?.project.transcripts.isEmpty ?? true)
        Divider()
        Button("Detect Scenes") { editor?.detectScenes() }
        Button("Add Beat Markers") { editor?.addBeatMarkers() }
        Button("Normalize Loudness") { editor?.normalizeLoudness() }
        Divider()
        Menu("Remove Background") {
            Button("People") { editor?.removeBackground(.people) }
            Button("Any Subject") { editor?.removeBackground(.subject) }
        }
        Button("Stabilize") { editor?.stabilize() }
        Button("Blur Faces") { editor?.redactFaces() }
        Button("Isolate Voice") { editor?.isolateVoice() }
        Button("Reverse Clip") { editor?.reverse() }
    }
}
