import FolioKit
import SwiftUI

/// The History panel: named snapshots to save and return to, and the log of agent edits with
/// "undo this action". It reads the `<project>.folio-video-history` folder the agent tools write.
struct HistoryView: View {
    let editor: TimelineEditor
    @State private var index = ProjectHistory.Index()
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("History").font(.system(size: 17, weight: .semibold)).foregroundStyle(Hero.foreground)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.hero(.tertiary, size: .sm))
            }
            if editor.history == nil {
                Text("Save the project first. Its history is kept beside the file.").font(.system(size: 13)).foregroundStyle(Hero.muted)
            } else {
                HStack {
                    TextField("Snapshot name", text: $name).textFieldStyle(.hero)
                    Button("Save Snapshot") {
                        editor.saveSnapshot(named: name)
                        name = ""
                        reload()
                    }
                    .buttonStyle(.hero(.primary, size: .sm))
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        section("Snapshots")
                        if index.snapshots.isEmpty { empty("None yet. A snapshot keeps the project as it is now.") }
                        ForEach(index.snapshots.reversed(), id: \.uid) { s in
                            row(s.name, detail: date(s.time) + (s.note.map { " · \($0)" } ?? "")) {
                                Button("Restore") {
                                    editor.restoreSnapshot(s.name)
                                    reload()
                                }
                                Button("Delete") {
                                    editor.deleteSnapshot(s.name)
                                    reload()
                                }
                            }
                        }
                        section("Actions").padding(.top, 8)
                        if index.actions.isEmpty { empty("Edits made by an agent (folio_video_edit) are listed here.") }
                        ForEach(index.actions.reversed(), id: \.id) { a in
                            row("\(a.id)  \(a.summary)", detail: date(a.time)) {
                                Button("Undo This") {
                                    editor.undoAction(a.id)
                                    reload()
                                }
                                .help("Puts the project back as it was before this action, and reverts the actions after it")
                            }
                        }
                    }
                }
                .frame(height: 320)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Hero.surface)
        .onAppear(perform: reload)
    }

    private func reload() { index = editor.history?.load() ?? ProjectHistory.Index() }

    private func date(_ t: Double) -> String { Date(timeIntervalSince1970: t).formatted(date: .abbreviated, time: .shortened) }

    private func section(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Hero.muted)
    }

    private func empty(_ text: String) -> some View { Text(text).font(.system(size: 12)).foregroundStyle(Hero.muted) }

    private func row<Buttons: View>(_ title: String, detail: String, @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Hero.foreground).lineLimit(1)
                Text(detail).font(.system(size: 11)).foregroundStyle(Hero.muted).lineLimit(1)
            }
            Spacer()
            buttons().buttonStyle(.hero(.ghost, size: .sm))
        }
    }
}

/// Project settings: frame rate, resolution, aspect ratio and SDR or HDR.
struct ProjectSettingsSheet: View {
    let editor: TimelineEditor
    @State private var width = 1920
    @State private var height = 1080
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let settings = editor.project.settings
        VStack(alignment: .leading, spacing: 16) {
            Text("Project Settings").font(.system(size: 17, weight: .semibold)).foregroundStyle(Hero.foreground)
            Picker("Frame rate", selection: Binding(get: { settings.frameRate }, set: { editor.setFrameRate($0) })) {
                ForEach(FrameRate.presets, id: \.self) { Text($0.description + " fps").tag($0) }
            }
            .disabled(editor.hasClips)
            if editor.hasClips {
                Text("The frame rate is set before clips are placed; changing it later would move cuts off the frame grid.")
                    .font(.system(size: 12)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
            }
            Picker("Aspect ratio", selection: Binding(get: { settings.canvas.aspect }, set: { if let a = $0 { editor.setCanvas(a) } })) {
                ForEach(AspectPreset.allCases, id: \.self) { Text("\($0.rawValue)  \($0.name)").tag(Optional($0)) }
                if settings.canvas.aspect == nil { Text("Custom").tag(AspectPreset?.none) }
            }
            HStack {
                Text("Resolution")
                TextField("Width", value: $width, format: .number).textFieldStyle(.hero).frame(width: 80)
                Text("×")
                TextField("Height", value: $height, format: .number).textFieldStyle(.hero).frame(width: 80)
                Button("Apply") { editor.setResolution(width: min(max(width, 16), 8192), height: min(max(height, 16), 8192)) }
                    .buttonStyle(.hero(.tertiary, size: .sm))
                Menu("Presets") {
                    ForEach([("720p", 720), ("1080p", 1080), ("2K", 1440), ("4K", 2160)], id: \.0) { name, edge in
                        Button(name) {
                            let ratio = Double(settings.canvas.width) / Double(settings.canvas.height)
                            editor.setResolution(
                                width: ratio >= 1 ? Int(Double(edge) * ratio) : edge, height: ratio >= 1 ? edge : Int(Double(edge) / ratio))
                        }
                    }
                }
                .fixedSize()
            }
            Picker("Dynamic range", selection: Binding(get: { settings.colorSpace }, set: { editor.setColorSpace($0) })) {
                Text("SDR (Rec. 709)").tag(ColorSpace.rec709)
                Text("SDR (Display P3)").tag(ColorSpace.displayP3)
                Text("HDR (HLG)").tag(ColorSpace.rec2020HLG)
                Text("HDR (PQ)").tag(ColorSpace.rec2020PQ)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.hero(.primary, size: .sm))
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Hero.surface)
        .onAppear {
            width = settings.canvas.width
            height = settings.canvas.height
        }
    }
}

/// The timeline picker in the toolbar: switch, create, duplicate, rename, delete.
struct TimelinePicker: View {
    let editor: TimelineEditor
    @State private var renaming = false
    @State private var name = ""

    var body: some View {
        Menu {
            ForEach(editor.project.timelines, id: \.id) { t in
                Button {
                    editor.switchTimeline(t.id)
                } label: {
                    Label(t.name, systemImage: t.isActive ? "checkmark" : "")
                }
            }
            Divider()
            Button("New Timeline") { editor.newTimeline(copying: false) }
            Button("Duplicate as Version") { editor.newTimeline(copying: true) }
            Button("Rename…") {
                name = editor.project.activeTimelineName
                renaming = true
            }
            Button("Delete Timeline") { editor.deleteTimeline(editor.project.activeTimelineID) }
                .disabled(editor.project.timelines.count < 2)
        } label: {
            Label(editor.project.activeTimelineName, systemImage: "rectangle.stack").font(.system(size: 13, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Timelines")
        .alert("Rename Timeline", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Rename") { editor.renameTimeline(editor.project.activeTimelineID, to: name) }
            Button("Cancel", role: .cancel) {}
        }
    }
}
