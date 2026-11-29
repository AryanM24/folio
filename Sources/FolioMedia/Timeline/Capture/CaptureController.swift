import AppKit
import FolioKit
import Observation
import SwiftUI

extension TimelineEditor {
    /// Turns on Timeline › Record: each kind opens the record panel for this window, and the
    /// finished take lands at the playhead it was started from.
    func enableRecording() {
        guard onRecord == nil else { return }
        let capture = CaptureController(editor: self)
        onRecord = { kind, time in capture.open(kind, at: time) }
        adoptPendingRecordings()
    }

    /// Takes that finished after this project's window closed go into its media bin now.
    func adoptPendingRecordings() {
        guard let fileURL else { return }
        let urls = PendingRecordings.take(for: fileURL)
        guard !urls.isEmpty else { return }
        Task {
            for url in urls {
                do {
                    let source = try await MediaImport.source(for: url)
                    perform("Add Recording") { $0.sources.append(source) }
                } catch {
                    report(error, title: "Couldn’t add “\(url.lastPathComponent)”")
                }
            }
        }
    }
}

/// Runs one recording at a time for an editor window: the floating panel, the countdown,
/// the recorder, the pointer log, and putting the file into the project.
@Observable
final class CaptureController {
    private(set) var kind = RecordingKind.voiceOver
    private(set) var state = CaptureState.ready
    /// Asking for permission or showing the screen picker.
    private(set) var isPreparing = false
    private(set) var level = 0.0
    private(set) var startedAt: Date?
    /// Where the clip goes.
    private(set) var at = Time.zero

    var showsCursor = true
    var recordsSystemAudio = true
    var recordsMicrophone = true
    var zoomsOnClicks = false
    var recordsArea = false
    /// The chosen devices; nil is the system default.
    var cameraID: String?
    var microphoneID: String?
    private(set) var cameras: [CaptureDevices.Device] = []
    private(set) var microphones: [CaptureDevices.Device] = []

    @ObservationIgnored private weak var editor: TimelineEditor?
    @ObservationIgnored private var recorder: (any Recorder)?
    @ObservationIgnored private var cursor: CursorRecorder?
    @ObservationIgnored private var url: URL?
    /// The project file the take is for, so a take that outlives its window can wait for it.
    @ObservationIgnored private var project: URL?
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private let log = Log.make("Capture")

    init(editor: TimelineEditor) { self.editor = editor }

    static let countdown = 3

    func open(_ kind: RecordingKind, at time: Time) {
        if state.isBusy || isPreparing { return showPanel() }
        self.kind = kind
        at = time
        state = .ready
        level = 0
        cameras = kind == .camera ? CaptureDevices.list(.video) : []
        microphones = CaptureDevices.list(.audio)
        cameraID = CaptureDevices.resolve(cameraID, among: cameras.map(\.id))
        microphoneID = CaptureDevices.resolve(microphoneID, among: microphones.map(\.id))
        showPanel()
    }

    func start() {
        guard !state.isBusy, !isPreparing else { return }
        let recorder = makeRecorder()
        self.recorder = recorder
        isPreparing = true
        Task {
            do {
                try await recorder.prepare()
                isPreparing = false
                state.handle(.start(countdown: Self.countdown))
                while case .countdown = state {
                    try await Task.sleep(for: .seconds(1))
                    state.handle(.tick)
                }
                // Cancelled during the countdown.
                guard state == .recording else { return finishPicker() }
                let url = try RecordingFiles.newURL(for: kind)
                self.url = url
                project = editor?.fileURL
                try await recorder.start(to: url)
                startedAt = .now
                if kind == .screen, let screen = recorder as? ScreenRecorder {
                    cursor = CursorRecorder(area: screen.area)
                    cursor?.begin()
                }
                if kind == .voiceOver, let editor {
                    // Play the project from the playhead so the voice can follow the picture.
                    editor.seek(to: at)
                    editor.player.play()
                }
                log.info("Recording \(self.kind.rawValue, privacy: .public)")
            } catch {
                isPreparing = false
                fail(error)
            }
        }
    }

    /// Cancel before recording starts; closes the panel when nothing is running.
    func cancel() {
        switch state {
        case .countdown: state.handle(.cancel)
        case .recording, .finishing: return
        default:
            recorder = nil
            panel?.close()
        }
    }

    /// Stops, closes the file, and adds it to the project at the playhead it started from.
    func stop() {
        guard state == .recording, let recorder, let url else { return }
        state.handle(.stop)
        editor?.player.pause()
        Task {
            do {
                try await recorder.stop()
                var pointer: CursorLog?
                if let cursor {
                    pointer = cursor.result
                    // The take matters more than its pointer log.
                    do { try cursor.finish(savingNextTo: url) } catch {
                        log.error("Pointer log not saved: \(error.localizedDescription, privacy: .public)")
                    }
                    self.cursor = nil
                }
                if let editor {
                    let source = try await MediaImport.source(for: url)
                    if !add(source, to: editor, pointer: pointer) {
                        throw FolioError(
                            "“\(url.lastPathComponent)” is saved in Movies › Folio Recordings, but it couldn’t be added to the project.")
                    }
                } else if let project {
                    // The window closed while recording: the take waits for the project to open again.
                    try PendingRecordings.add(url, for: project)
                } else {
                    throw FolioError(
                        "The project closed before it was saved, so “\(url.lastPathComponent)” is in Movies › Folio Recordings instead.")
                }
                state.handle(.finished)
                self.recorder = nil
                panel?.close()
            } catch {
                fail(error)
            }
        }
    }

    private func add(_ source: MediaSource, to editor: TimelineEditor, pointer: CursorLog?) -> Bool {
        let kind = kind, at = at
        let trim = RecordingLatency.trim(inputLatency: recorder?.latency ?? 0, rate: editor.rate)
        let zoom = zoomsOnClicks ? pointer : nil
        return editor.perform("Add \(kind.fileTitle)") { p in
            let id = try p.placeRecording(source, kind: kind, at: at, trim: trim)
            if let zoom, let (t, i) = p.location(of: id) {
                let keys = AutoZoom.keyframes(for: zoom, trim: trim, rate: p.frameRate)
                p.tracks[t].clips[i].transform.scale = keys.scale
                p.tracks[t].clips[i].transform.position = keys.position
            }
            return id
        } != nil
    }

    private func fail(_ error: any Error) {
        cursor = nil
        finishPicker()
        if error is CancellationError {
            // The screen picker was dismissed: back to the options, nothing to say.
            state = .ready
            return
        }
        log.error("Recording failed: \(error.localizedDescription, privacy: .public)")
        state.handle(.failed(error.localizedDescription))
    }

    private func finishPicker() {
        if kind == .screen { ScreenPicker.finish() }
    }

    private func makeRecorder() -> any Recorder {
        switch kind {
        case .voiceOver:
            let r = VoiceOverRecorder()
            r.onLevel = { [weak self] in self?.level = $0 }
            r.microphoneID = microphoneID
            return r
        case .screen:
            let r = ScreenRecorder()
            r.showsCursor = showsCursor
            r.capturesSystemAudio = recordsSystemAudio
            r.capturesMicrophone = recordsMicrophone
            r.microphoneID = microphoneID
            r.selectsArea = recordsArea
            return r
        case .camera:
            let r = CameraRecorder()
            r.cameraID = cameraID
            r.microphoneID = microphoneID
            return r
        }
    }

    private func showPanel() {
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 340, height: 220),
                styleMask: [.titled, .closable, .utilityWindow, .fullSizeContentView],
                backing: .buffered, defer: true)
            panel.titlebarAppearsTransparent = true
            panel.titleVisibility = .hidden
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            // Keep the panel itself out of screen recordings.
            panel.sharingType = .none
            panel.contentView = NSHostingView(rootView: RecordingPanel(capture: self))
            if let frame = editor?.window?.frame {
                panel.setFrameTopLeftPoint(NSPoint(x: frame.maxX - 360, y: frame.maxY - 60))
            } else {
                panel.center()
            }
            self.panel = panel
        }
        panel?.title = kind.title.replacingOccurrences(of: "…", with: "")
        panel?.makeKeyAndOrderFront(nil)
    }
}

/// The small floating panel: options, then the countdown, then a timer and Stop.
struct RecordingPanel: View {
    let capture: CaptureController

    var body: some View {
        @Bindable var capture = capture
        VStack(alignment: .leading, spacing: 14) {
            Text(heading).font(.system(size: 15, weight: .semibold)).foregroundStyle(Hero.foreground)
            switch capture.state {
            case .countdown(let n):
                Text("\(n)").font(.system(size: 44, weight: .semibold).monospacedDigit())
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Starting in \(n)")
            case .recording, .finishing:
                HStack(spacing: 8) {
                    Circle().fill(Hero.danger).frame(width: 8, height: 8)
                    if let started = capture.startedAt {
                        TimelineView(.periodic(from: started, by: 1)) { context in
                            Text(Timecode.ruler(context.date.timeIntervalSince(started), step: 1))
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                        }
                    }
                    if capture.state == .finishing { Text("Adding to the project…").foregroundStyle(Hero.muted) }
                }
                if capture.kind == .voiceOver { meter }
            default:
                Text(note).font(.system(size: 13)).foregroundStyle(Hero.muted).fixedSize(horizontal: false, vertical: true)
                if capture.kind == .screen {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Record part of the screen", isOn: $capture.recordsArea)
                        Toggle("Show the pointer", isOn: $capture.showsCursor)
                        Toggle("Record system audio", isOn: $capture.recordsSystemAudio)
                        Toggle("Record the microphone", isOn: $capture.recordsMicrophone)
                        Toggle("Zoom in on clicks", isOn: $capture.zoomsOnClicks)
                    }
                    .toggleStyle(.hero)
                    .font(.system(size: 13))
                }
                devicePickers
            }
            if case .failed(let message) = capture.state {
                Text(message).font(.system(size: 13)).foregroundStyle(Hero.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                switch capture.state {
                case .recording, .finishing:
                    Button("Stop", systemImage: "stop.fill") { capture.stop() }
                        .buttonStyle(.hero(.danger))
                        .keyboardShortcut(.defaultAction)
                        .disabled(capture.state == .finishing)
                default:
                    Button("Cancel") { capture.cancel() }
                        .buttonStyle(.hero(.tertiary))
                        .keyboardShortcut(.cancelAction)
                    Button("Start recording") { capture.start() }
                        .buttonStyle(.hero(.primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(capture.isPreparing || capture.state.isBusy)
                }
            }
        }
        .padding(20)
        .padding(.top, 8)
        .frame(width: 340)
        .background(Hero.surface)
    }

    /// Camera and microphone choices, where the kind uses them and there's more than one.
    @ViewBuilder private var devicePickers: some View {
        @Bindable var capture = capture
        VStack(alignment: .leading, spacing: 8) {
            if capture.kind == .camera, capture.cameras.count > 1 {
                Picker("Camera", selection: $capture.cameraID) {
                    Text("Default").tag(String?.none)
                    ForEach(capture.cameras) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            if capture.kind != .screen || capture.recordsMicrophone, capture.microphones.count > 1 {
                Picker("Microphone", selection: $capture.microphoneID) {
                    Text("Default").tag(String?.none)
                    ForEach(capture.microphones) { Text($0.name).tag(Optional($0.id)) }
                }
            }
        }
        .font(.system(size: 13))
    }

    private var heading: String {
        switch capture.kind {
        case .voiceOver: "Record a voice-over"
        case .screen: "Record the screen"
        case .camera: "Record the camera"
        }
    }

    private var note: String {
        let at = Timecode.ruler(capture.at.seconds, step: 1)
        let text =
            switch capture.kind {
            case .voiceOver: "The project plays from \(at) while you speak. The take goes on an audio track at \(at)."
            case .screen:
                (capture.recordsArea ? "Drag across the screen to choose the area next" : "Choose a display or window next")
                    + ". The recording goes into the timeline at \(at)."
            case .camera: "The clip goes into the timeline at \(at), as a round inset when there’s picture there."
            }
        return text + " Files are saved in Movies › Folio Recordings."
    }

    private var meter: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Hero.default)
                Capsule().fill(Hero.accent).frame(width: g.size.width * capture.level)
            }
        }
        .frame(height: 6)
        .animation(.linear(duration: 0.08), value: capture.level)
        .accessibilityLabel("Input level")
        .accessibilityValue("\(Int(capture.level * 100)) percent")
    }
}
