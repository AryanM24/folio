import AVKit
import FolioKit
public import SwiftUI

/// The video project window: toolbar, media bin, viewer and inspector over the timeline,
/// with a status bar. Mount with `DocumentGroup(newDocument: { VideoProjectDocument() })`.
public struct TimelineEditorView: View {
    private let document: VideoProjectDocument
    @State private var editor: TimelineEditor
    @State private var timelineHeight: CGFloat = 260
    @Environment(\.undoManager) private var undoManager
    @Environment(\.documentConfiguration) private var configuration

    public init(document: VideoProjectDocument) {
        self.document = document
        _editor = State(initialValue: TimelineEditor(store: document.store))
    }

    public var body: some View {
        VStack(spacing: 0) {
            EditorToolbar(editor: editor)
            HStack(spacing: 0) {
                MediaBinView(editor: editor)
                    .frame(width: 264)
                ViewerView(editor: editor)
                InspectorView(editor: editor)
                    .frame(width: 296)
                if editor.showsChat { AgentChatView(editor: editor) }
            }
            .frame(minHeight: 300)
            resizeHandle
            TimelinePanel(editor: editor)
                .frame(height: timelineHeight)
                .background(Hero.background)
            EditorStatusBar(editor: editor)
        }
        .frame(minWidth: 1040, minHeight: 660)
        .background(Hero.background)
        .focusedSceneValue(\.timelineEditor, editor)
        .sheet(isPresented: Binding(get: { editor.showsExport }, set: { editor.showsExport = $0 })) {
            ExportSheet(editor: editor)
        }
        .sheet(isPresented: Binding(get: { editor.showsGenerate }, set: { editor.showsGenerate = $0 })) { GenerateSheet(editor: editor) }
        .sheet(isPresented: Binding(get: { editor.aiPrompt != nil }, set: { if !$0 { editor.aiPrompt = nil } })) {
            if let kind = editor.aiPrompt { AIPromptSheet(editor: editor, kind: kind) }
        }
        .sheet(isPresented: Binding(get: { editor.showsHistory }, set: { editor.showsHistory = $0 })) { HistoryView(editor: editor) }
        .sheet(isPresented: Binding(get: { editor.showsSettings }, set: { editor.showsSettings = $0 })) {
            ProjectSettingsSheet(editor: editor)
        }
        .sheet(isPresented: Binding(get: { editor.showsExportQueue }, set: { editor.showsExportQueue = $0 })) {
            ExportQueueView(editor: editor)
        }
        .dropDestination(for: URL.self) { urls, _ in
            Task { await editor.importMedia(urls) }
            return true
        }
        .onAppear {
            document.store.undoManager = undoManager
            editor.fileURL = configuration?.fileURL
            editor.enableRecording()
            #if DEBUG
                editor.applyDemoStateIfRequested()
            #endif
        }
        .onChange(of: undoManager) { document.store.undoManager = undoManager }
        .onChange(of: configuration?.fileURL) { editor.fileURL = configuration?.fileURL }
        .task {
            // After first paint: filmstrips, waveforms and the first preview.
            editor.loadPreviews()
            await editor.rebuild()
        }
        .onDisappear { editor.player.pause() }
    }

    /// Drag to give the timeline more or less room (at least 180 pt).
    private var resizeHandle: some View {
        Rectangle().fill(Hero.separator).frame(height: 1)
            .frame(maxWidth: .infinity, minHeight: 7)
            .contentShape(.rect)
            .pointerStyle(.frameResize(position: .top))
            .gesture(
                DragGesture().onChanged { value in
                    timelineHeight = min(max(180, timelineHeight - value.translation.height), 600)
                }
            )
            .accessibilityLabel("Resize timeline")
    }
}

/// The bar over the window: undo, tools, snapping, canvas shape, add title or transition, export.
struct EditorToolbar: View {
    let editor: TimelineEditor
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                icon("arrow.uturn.backward", "Undo") { undoManager?.undo() }
                    .disabled(undoManager?.canUndo != true)
                icon("arrow.uturn.forward", "Redo") { undoManager?.redo() }
                    .disabled(undoManager?.canRedo != true)
            }
            HeroToolbarDivider()
            HStack(spacing: 2) {
                ForEach(EditTool.allCases, id: \.self) { tool in
                    icon(tool.symbol, tool.title, selected: editor.tool == tool) { editor.tool = tool }
                }
            }
            HeroToolbarDivider()
            icon(
                "arrow.right.and.line.vertical.and.arrow.left", editor.snapping ? "Snapping on (N)" : "Snapping off (N)",
                selected: editor.snapping
            ) {
                editor.snapping.toggle()
            }
            icon("scissors", "Split at playhead (⌘B)") { editor.splitAtPlayhead() }
            icon("flag", "Add marker (M)") { editor.addMarker() }
            HeroToolbarDivider()
            TimelinePicker(editor: editor)
            icon("slider.horizontal.3", "Project settings") { editor.showsSettings = true }
            icon("clock.arrow.circlepath", "History and snapshots") { editor.showsHistory = true }
            icon("sparkles", editor.showsChat ? "Hide agent chat" : "Show agent chat", selected: editor.showsChat) {
                editor.showsChat.toggle()
            }
            HeroToolbarDivider()
            Menu {
                ForEach(AspectPreset.allCases, id: \.self) { preset in
                    Button(preset.rawValue) { editor.setCanvas(preset) }
                }
            } label: {
                Label(
                    editor.project.settings.canvas.aspect?.rawValue
                        ?? "\(editor.project.settings.canvas.width)×\(editor.project.settings.canvas.height)", systemImage: "aspectratio"
                )
                .font(.system(size: 13, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Canvas shape")
            Button("Title", systemImage: "textformat") { editor.addTitle() }
                .buttonStyle(.hero(.ghost, size: .sm))
            Menu {
                ForEach(ClipTransition.Kind.allCases, id: \.self) { kind in
                    Button(kind.title) { editor.addTransition(kind) }
                }
            } label: {
                Label("Transition", systemImage: "square.on.square").font(.system(size: 13, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(editor.selection.isEmpty)
            Spacer()
            Button("Import…", systemImage: "plus") { editor.chooseMedia() }
                .buttonStyle(.hero(.tertiary, size: .sm))
            Button("Export…", systemImage: "square.and.arrow.up") { editor.showsExport = true }
                .buttonStyle(.hero(.primary, size: .sm))
                .disabled(editor.project.duration == .zero)
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(Hero.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Hero.separator).frame(height: 1) }
    }

    private func icon(_ symbol: String, _ help: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true, isSelected: selected))
            .help(help)
            .accessibilityLabel(help)
    }
}

/// Selection, length, background work and the last export.
struct EditorStatusBar: View {
    let editor: TimelineEditor

    var body: some View {
        StatusBar {
            Text(selectionText)
            Text("Duration \(Timecode.string(editor.project.duration, rate: editor.rate))")
            Text("\(editor.project.settings.canvas.width)×\(editor.project.settings.canvas.height) · \(editor.rate.description) fps")
            if editor.missing.isEmpty == false {
                HeroChip("\(editor.missing.count) missing", tone: .danger)
            }
            if editor.pending.isEmpty == false && editor.activities.isEmpty {
                HeroChip("Needs analysis: use the Tools menu", tone: .warning)
            }
            Spacer()
            ForEach(editor.activities) { activity in
                HStack(spacing: 6) {
                    HeroChip(activity.fraction.map { "\(activity.title) \(Int($0 * 100)) %" } ?? "\(activity.title)…", tone: .accent)
                    Button {
                        editor.cancel(activity)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Hero.muted)
                    .accessibilityLabel("Cancel \(activity.title)")
                }
            }
            if let running = editor.exportJobs.first(where: { !$0.status.isFinished }) {
                let waiting = editor.exportJobs.filter { !$0.status.isFinished }.count
                Button {
                    editor.showsExportQueue = true
                } label: {
                    HeroChip(
                        "Exporting \(Int(running.progress * 100)) %" + (waiting > 1 ? " · \(waiting - 1) queued" : ""), tone: .accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show the export queue")
            }
            if let saved = editor.lastExport {
                Button("Exported “\(saved.lastPathComponent)” · Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([saved])
                }
                .buttonStyle(.plain)
                .foregroundStyle(Hero.accentSoftForeground)
            }
        }
    }

    private var selectionText: String {
        let clips = editor.selectedClips
        guard let first = clips.first, let last = clips.map(\.end).max() else { return "No selection" }
        let span = Timecode.string(last - first.start, rate: editor.rate)
        return clips.count == 1 ? "1 clip · \(span)" : "\(clips.count) clips · \(span)"
    }
}

nonisolated extension ClipTransition.Kind {
    var title: String {
        switch self {
        case .dissolve: "Cross Dissolve"
        case .fadeThroughBlack: "Fade Through Black"
        case .fadeThroughWhite: "Fade Through White"
        case .wipe: "Wipe"
        case .slide: "Slide"
        case .push: "Push"
        case .zoom: "Zoom"
        case .bars: "Bars"
        case .copyMachine: "Copy Machine"
        case .pageCurl: "Page Curl"
        case .ripple: "Ripple"
        case .flash: "Flash"
        case .accordion: "Accordion"
        case .mod: "Mod"
        }
    }
}

// Spelled out instead of `@Entry`: the Command Line Tools don’t ship SwiftUI’s macro plugin.
private struct TimelineEditorKey: FocusedValueKey { typealias Value = TimelineEditor }

extension FocusedValues {
    var timelineEditor: TimelineEditor? {
        get { self[TimelineEditorKey.self] }
        set { self[TimelineEditorKey.self] = newValue }
    }
}
