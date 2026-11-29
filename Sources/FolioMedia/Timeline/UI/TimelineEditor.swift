import AVFoundation
import AppKit
import FolioKit
import Observation
import UniformTypeIdentifiers

/// A background job shown as a chip in the status bar: an analysis pass or an export.
struct EditorActivity: Identifiable {
    let id = UUID()
    var title: String
    /// 0…1, or `nil` while it can’t say.
    var fraction: Double?
    var task: Task<Void, Never>?
}

/// What a recording captures. `Timeline/Capture` sets `TimelineEditor.onRecord`; until it's
/// set (as in tests), the Record menu items stay disabled.
enum RecordingKind: String, CaseIterable, Sendable {
    case voiceOver, screen, camera

    var title: String {
        switch self {
        case .voiceOver: "Record Voice-over…"
        case .screen: "Record Screen…"
        case .camera: "Record Camera…"
        }
    }
}

enum InspectorTab: String, CaseIterable, Hashable {
    case video, color, audio, speed, text, captions
    var title: String { rawValue.capitalized }
}

enum BinTab: String, CaseIterable, Hashable {
    case media, assets, transcript
    var title: String { rawValue.capitalized }
}

/// State and actions for one video project window. The views, the menu bar
/// (`TimelineCommands`) and the AppKit timeline all drive this one object, and every
/// change to the project goes through `perform`, which makes it one undo step.
@Observable
final class TimelineEditor {
    let store: ProjectStore
    let player = AVPlayer()
    /// The project file, once saved: where save panels start.
    var fileURL: URL? {
        didSet { if let folder = fileURL?.deletingLastPathComponent() { store.rebase(onto: folder) } }
    }
    private(set) var playhead = Time.zero
    private(set) var isPlaying = false
    var selection: Set<ClipID> = []
    var tool = EditTool.arrow
    var snapping = true
    var scale = TimelineScale()
    var inspectorTab = InspectorTab.video
    var binTab = BinTab.media
    /// The media bin's filter: words in a name or tag (and what Search Footage looks for), and the open folder.
    var binQuery = ""
    var binFolder: FolderID?
    /// What the last footage search found, and the shared assets folder's contents.
    var footageHits: [FootageHit] = []
    var assets: [AssetLibrary.Asset] = []
    var showsExport = false
    var showsGenerate = false
    /// The AI transition or AI edit prompt sheet, when shown.
    var aiPrompt: AIPromptSheet.Kind?
    var showsHistory = false
    var showsSettings = false
    /// The scopes panel under the viewer.
    var showsScopes = false
    /// Counts player rebuilds, so the scopes redraw when the picture changes.
    private(set) var previewRevision = 0
    /// A stretch of the timeline picked on the ruler (shift-drag), for range markers and, later, an agent chat.
    var rangeSelection: TimeRange?
    /// Exports run one at a time through this queue; `exportJobs` mirrors it for the views.
    @ObservationIgnored let exportQueue = ExportQueue()
    var exportJobs: [ExportQueue.Job] = []
    var showsExportQueue = false
    /// The agent chat panel at the window's right edge, and its state.
    var showsChat = false
    @ObservationIgnored let chat = AgentChat()
    /// The last file exported, for the status bar link.
    var lastExport: URL?
    private(set) var activities: [EditorActivity] = []
    /// Filmstrip frames and waveform peaks per source, for the timeline.
    private(set) var thumbnails: [SourceID: [CGImage?]] = [:]
    private(set) var peaks: [SourceID: [Float]] = [:]
    /// Analyses clips asked for that aren’t ready (they render without them for now).
    private(set) var pending: Set<PendingAnalysis> = []
    private(set) var missing: Set<SourceID> = []
    /// The last error, for the status bar and tests.
    private(set) var lastError: String?
    /// Off in tests: no player item is built after edits.
    var livePreview = true
    /// The hook capture plugs into: called with what to record and the playhead, where the
    /// recording should land. `nil` disables the Record menu.
    var onRecord: ((RecordingKind, Time) -> Void)?
    weak var window: NSWindow?

    /// The timeline’s visible width, for Zoom to Fit.
    @ObservationIgnored var visibleWidth: CGFloat = 900
    @ObservationIgnored private var exportObserver: UUID?
    @ObservationIgnored private var rebuildTask: Task<Void, Never>?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var loadedPreviews: Set<SourceID> = []
    @ObservationIgnored let log = Log.make("TimelineEditor")

    init(store: ProjectStore) {
        self.store = store
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.playerMoved(to: time) }
        }
        chat.editor = self
        observeProject()
        exportObserver = exportQueue.observe { [weak self] in
            Task { @MainActor in self?.exportQueueChanged() }
        }
    }

    var project: Project { store.project }
    var rate: FrameRate { store.project.frameRate }

    // MARK: Undoable edits

    /// Runs `body` as one undo step named `name`. A thrown `EditError` becomes an alert
    /// and leaves the project untouched.
    @discardableResult
    func perform<T>(_ name: String, _ body: (inout Project) throws -> T) -> T? {
        do {
            let result = try store.edit(name, body)
            lastError = nil
            return result
        } catch {
            report(error, title: "Couldn’t \(name.lowercased())")
            return nil
        }
    }

    func report(_ error: any Error, title: String) {
        lastError = error.localizedDescription
        log.error("\(title, privacy: .public): \(error.localizedDescription, privacy: .public)")
        if let window { Alert.show(error, title: title, window: window) }
    }

    /// Re-renders the preview whenever the project changes, including by undo and redo.
    private func observeProject() {
        withObservationTracking {
            _ = store.project
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.projectChanged()
                self.observeProject()
            }
        }
    }

    private func projectChanged() {
        selection = selection.filter { project.clip($0) != nil }
        if playhead > project.duration { playhead = project.duration }
        loadPreviews()
        scheduleRebuild()
    }

    // MARK: Preview

    func scheduleRebuild(after delay: Duration = .milliseconds(80)) {
        guard livePreview else { return }
        rebuildTask?.cancel()
        rebuildTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.rebuild()
        }
    }

    /// Builds the preview at half size and swaps it in at the same playhead.
    func rebuild() async {
        let project = store.project
        guard project.duration > .zero else {
            player.replaceCurrentItem(with: nil)
            return
        }
        var options = RenderOptions()
        options.scale = 0.5
        options.analysis = CachedAnalysis()
        do {
            let render = try await TimelineBuilder.build(project, options: options)
            guard !Task.isCancelled else { return }
            pending = render.pending
            missing = render.missing
            let resume = player.rate
            player.replaceCurrentItem(with: render.makePlayerItem())
            previewRevision += 1
            await player.seek(to: playhead.cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
            if resume != 0 { player.rate = resume }
        } catch {
            log.error("Preview build failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func playerMoved(to time: CMTime) {
        isPlaying = player.rate != 0
        guard isPlaying, let t = Time(time) else { return }
        playhead = min(rate.snap(t), project.duration)
    }

    // MARK: Transport

    func togglePlay() {
        if player.rate != 0 {
            player.pause()
        } else {
            if playhead >= project.duration { seek(to: .zero) }
            player.play()
        }
        isPlaying = player.rate != 0
    }

    func shuttle(_ key: Shuttle.Key) {
        let canReverse = player.currentItem?.canPlayReverse ?? false
        if key == .reverse, !canReverse { return step(by: -1) }
        player.rate = Shuttle.rate(after: key, current: player.rate, canReverse: canReverse)
        isPlaying = player.rate != 0
    }

    /// Exactly `frames` frames on the project’s grid.
    func step(by frames: Int) {
        player.pause()
        isPlaying = false
        seek(to: playhead + rate.frameDuration * Int64(frames))
    }

    func seek(to time: Time) {
        playhead = min(max(.zero, rate.snap(time)), project.duration)
        player.seek(to: playhead.cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func handle(_ key: PlayerKey) {
        switch key {
        case .playPause: togglePlay()
        case .shuttle(let s): shuttle(s)
        case .step(let n): step(by: n)
        // In and out points belong to the viewer; the timeline edits at the playhead.
        case .markIn, .markOut: break
        }
    }

    // MARK: Previews for the timeline

    /// Filmstrips and waveforms, read once per source after first paint.
    func loadPreviews() {
        guard livePreview else { return }
        for source in project.sources where !loadedPreviews.contains(source.id) {
            loadedPreviews.insert(source.id)
            guard case .found(let url) = source.resolve() else { continue }
            let id = source.id
            Task {
                if source.kind == .video {
                    thumbnails[id] = Array(repeating: nil, count: 24)
                    await Frames.filmstrip(url, count: 24, height: TimelineMetrics.videoLane * 2) { [weak self] i, image in
                        self?.thumbnails[id]?[i] = image
                    }
                }
                if source.hasAudio || source.kind == .audio, let values = try? await Waveform.peaks(for: url) {
                    peaks[id] = values
                }
            }
        }
    }

    // MARK: Background work

    /// Runs `work` as a chip in the status bar with progress, then refreshes the preview so
    /// whatever it cached (masks, reversed media) shows up.
    func runActivity(_ title: String, _ work: @escaping (@escaping @Sendable (Double) -> Void) async throws -> Void) {
        var activity = EditorActivity(title: title)
        let id = activity.id
        activity.task = Task {
            do {
                try await work { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, let i = self.activities.firstIndex(where: { $0.id == id }) else { return }
                        self.activities[i].fraction = fraction
                    }
                }
            } catch is CancellationError {
                log.info("\(title, privacy: .public) cancelled")
            } catch {
                report(error, title: "\(title) didn’t finish")
            }
            activities.removeAll { $0.id == id }
            scheduleRebuild()
        }
        activities.append(activity)
    }

    func cancel(_ activity: EditorActivity) { activity.task?.cancel() }
}
