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
        CommandMenu("Skills") { skills.disabled(editor == nil) }
        CommandGroup(after: .newItem) {
            Button("Open Project Package…") { TimelineEditor.openPackage() }
        }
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
        Menu("Layout") {
            ForEach(LayoutPreset.allCases, id: \.self) { preset in
                Button(preset.title) { editor?.applyLayout(preset) }
            }
        }
        Button("Link Clips") { editor?.linkSelection() }
        Button("Unlink Clips") { editor?.unlinkSelection() }
        Button("Replace Media…") { editor?.replaceMedia() }
        Menu("Blend Mode") {
            Button("Normal") { editor?.setBlendMode(nil) }
            ForEach(BlendMode.allCases, id: \.self) { mode in
                Button(mode.title) { editor?.setBlendMode(mode) }
            }
        }
        Menu("Multicam") {
            Button("Create Multicam from Selection") { editor?.createMulticam() }
            ForEach(Array((editor?.inspectedMulticam?.members.filter(\.hasPicture) ?? []).enumerated()), id: \.offset) { n, member in
                Button("Switch to \(member.label)") { editor?.switchAngle(member.label) }
                    .keyboardShortcut(KeyEquivalent(Character("\(min(n + 1, 9))")), modifiers: [.option])
            }
            Button("Dissolve Group") { editor?.dissolveMulticam() }
                .disabled(editor?.inspectedMulticam == nil)
        }
        Divider()
        Menu("Timelines") {
            ForEach(editor?.project.timelines ?? [], id: \.id) { t in
                Button(t.isActive ? "✓ \(t.name)" : t.name) { editor?.switchTimeline(t.id) }
            }
            Divider()
            Button("New Timeline") { editor?.newTimeline(copying: false) }
            Button("Duplicate as Version") { editor?.newTimeline(copying: true) }
        }
        Button("Project Settings…") { editor?.showsSettings = true }
        Button("History…") { editor?.showsHistory = true }
            .keyboardShortcut("y", modifiers: [.command, .option])
        Button("Add Range Marker from Range") { editor?.addRangeMarker() }
            .disabled(editor?.rangeSelection == nil)
        Button("Clear Range") { editor?.rangeSelection = nil }
            .disabled(editor?.rangeSelection == nil)
        Button("Add Range to Agent Chat") { editor?.addRangeToChat() }
            .disabled(editor?.rangeSelection == nil)
        Button(editor?.showsChat == true ? "Hide Agent Chat" : "Show Agent Chat") { editor?.showsChat.toggle() }
            .keyboardShortcut("a", modifiers: [.command, .option])
        Divider()
        Button("Zoom In") { editor?.zoom(by: 1.5) }
            .keyboardShortcut("=")
        Button("Zoom Out") { editor?.zoom(by: 1 / 1.5) }
            .keyboardShortcut("-")
        Button("Zoom to Fit") { editor?.zoomToFit() }
            .keyboardShortcut("z", modifiers: .shift)
        Button(editor?.showsScopes == true ? "Hide Scopes" : "Show Scopes") { editor?.showsScopes.toggle() }
        Divider()
        Button("Import Media…") { editor?.chooseMedia() }
            .keyboardShortcut("i")
        Menu("Record") {
            ForEach(RecordingKind.allCases, id: \.self) { kind in
                Button(kind.title) { editor?.record(kind) }
                    .disabled(editor?.onRecord == nil)
            }
        }
        Button("Export…") { editor?.showsExport = true }
            .keyboardShortcut("e", modifiers: [.command, .shift])
        Button("Export Queue…") { editor?.showsExportQueue = true }
        Menu("Export For Editing") {
            Button("Final Cut Pro XML (FCPXML)…") { editor?.exportInterchange(.fcpxml(version: "1.10")) }
            Menu("FCPXML Version") {
                ForEach(InterchangeFormat.fcpxmlVersions, id: \.self) { version in
                    Button("FCPXML \(version)…") { editor?.exportInterchange(.fcpxml(version: version)) }
                }
            }
            Button("Premiere Pro / Final Cut 7 XML…") { editor?.exportInterchange(.xmeml) }
            Divider()
            Button("Project Package (with media)…") { editor?.exportPackage() }
        }
        Menu("Save Frame at Playhead") {
            Button("PNG…") { editor?.captureFrame(as: .png) }
            Button("JPEG…") { editor?.captureFrame(as: .jpeg) }
            Button("HEIC…") { editor?.captureFrame(as: .heic) }
        }
    }

    /// Saved edits (JSON files in the skills folder) to run on this project, one undo step each.
    @ViewBuilder private var skills: some View {
        let saved = SkillLibrary.shared.list().skills
        if saved.isEmpty {
            Text("No saved skills yet")
        }
        ForEach(saved, id: \.name) { skill in
            Button(skill.name) { editor?.run(skill: skill) }
                .help(skill.description)
        }
        Divider()
        Button("Save Skill from Clipboard…") { editor?.saveSkillFromClipboard() }
        Button("Show Skills Folder") { editor?.revealSkills() }
    }

    @ViewBuilder private var tools: some View {
        Button("Auto Captions") { editor?.autoCaptions() }
        Button("Transcribe") { editor?.transcribe() }
        Button("Remove Silences") { editor?.removeSilences() }
        Button("Remove Filler Words") { editor?.removeFillerWords() }
            .disabled(editor?.project.transcripts.isEmpty ?? true)
        Button("Remove Repeated Words") { editor?.removeRepeatedWords() }
            .disabled(editor?.project.transcripts.isEmpty ?? true)
        Divider()
        Button("Split at Scene Changes") { editor?.detectScenes() }
        Button("Add Beat Markers") { editor?.addBeatMarkers() }
        Button("Normalize Loudness") { editor?.normalizeLoudness() }
        Divider()
        Menu("Remove Background") {
            Button("People") { editor?.removeBackground(.people) }
            Button("Any Subject") { editor?.removeBackground(.subject) }
        }
        Menu("Add Mask") {
            Button("Rectangle") { editor?.addMask(.rectangle) }
            Button("Ellipse") { editor?.addMask(.ellipse) }
            Button("Rounded Rectangle") { editor?.addMask(.roundedRect) }
            Button("Polygon") { editor?.addMask(.polygon) }
            Button("Follow People") { editor?.addMask(.person) }
            Button("Follow Subject") { editor?.addMask(.subject) }
        }
        Button("Stabilize") { editor?.stabilize() }
        Button("Blur Faces") { editor?.redactFaces() }
        Button("Isolate Voice") { editor?.isolateVoice() }
        Button("Reduce Noise") { editor?.reduceNoise(0.5) }
        Button("Reverse Clip") { editor?.reverse() }
        Divider()
        Menu("Reframe") {
            Button("To Vertical 9:16") { editor?.reframe(to: "9:16") }
            Button("To Square 1:1") { editor?.reframe(to: "1:1") }
            Button("To Widescreen 16:9") { editor?.reframe(to: "16:9") }
            Button("Follow Subject in Current Shape") { editor?.reframe(to: nil) }
        }
        Button("Upscale Clip 2×") { editor?.upscaleSelection() }
        Menu("Add Frames (Smoother Motion)") {
            ForEach([2, 3, 4], id: \.self) { n in Button("\(n)× the frames") { editor?.interpolateSelection(factor: n) } }
        }
        Divider()
        Menu("Generative AI (sends to a provider)") {
            Button("Generate…") { editor?.showsGenerate = true }
            Button("AI Transition…") { editor?.aiPrompt = .transition }
            Button("AI Edit…") { editor?.aiPrompt = .edit }
        }
    }
}
