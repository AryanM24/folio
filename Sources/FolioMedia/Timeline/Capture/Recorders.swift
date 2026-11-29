import AVFoundation
import AppKit
import CoreAudio
import FolioKit
import ScreenCaptureKit

/// One capture device behind the record panel. `prepare` asks for permission (and, for the
/// screen, what to record) before the countdown; `stop` returns once the file is complete.
protocol Recorder: AnyObject {
    func prepare() async throws
    func start(to url: URL) async throws
    func stop() async throws
    /// Seconds to cut from the start of the take so it lines up with the playhead.
    var latency: Double { get }
}

/// Microphone and camera access, with the plain-language message Folio shows when it's off.
nonisolated enum CapturePermission {
    static func require(_ media: AVMediaType) async throws {
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized: return
        case .notDetermined where await AVCaptureDevice.requestAccess(for: media): return
        default: throw denied(media == .audio ? "Microphone" : "Camera")
        }
    }

    static func allowed(_ media: AVMediaType) async -> Bool { (try? await require(media)) != nil }

    /// `pane` is the name of the list in System Settings › Privacy & Security.
    static func denied(_ pane: String) -> FolioError {
        let thing = pane == "Microphone" ? "the microphone" : pane == "Camera" ? "the camera" : "the screen"
        return FolioError(
            "Folio isn’t allowed to use \(thing). Turn on Folio in System Settings › Privacy & Security › \(pane), then try again.")
    }
}

/// The cameras and microphones the record panel offers. A chosen ID that's gone (unplugged) falls back to the default.
nonisolated enum CaptureDevices {
    struct Device: Hashable, Identifiable {
        let id: String
        let name: String
    }

    static func list(_ media: AVMediaType) -> [Device] {
        let types: [AVCaptureDevice.DeviceType] =
            media == .audio ? [.microphone] : [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera]
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: media, position: .unspecified).devices
            .map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// `id` when it's still among `available`, otherwise nil: the system default.
    static func resolve(_ id: String?, among available: [String]) -> String? {
        id.flatMap { available.contains($0) ? $0 : nil }
    }

    static func device(_ id: String?, _ media: AVMediaType) -> AVCaptureDevice? {
        id.flatMap(AVCaptureDevice.init(uniqueID:)) ?? AVCaptureDevice.default(for: media)
    }

    /// Points an engine's input at a microphone by its unique ID (a Core Audio device UID on the Mac).
    static func use(_ id: String, for input: AVAudioInputNode) throws {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var uid = id as CFString
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let found = withUnsafeMutablePointer(to: &uid) { qualifier in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), qualifier, &size, &device)
        }
        guard found == noErr, device != kAudioObjectUnknown, let unit = input.audioUnit else {
            throw FolioError("That microphone isn’t connected any more.")
        }
        let set = AudioUnitSetProperty(
            unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard set == noErr else { throw FolioError("Folio couldn’t switch to that microphone (\(set)).") }
    }
}

/// A result that arrives once, from any thread, and may arrive before anyone waits for it.
nonisolated final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Void, any Error>?
    private var waiter: CheckedContinuation<Void, any Error>?

    func resolve(_ value: Result<Void, any Error>) {
        lock.lock()
        guard result == nil else { return lock.unlock() }
        result = value
        let w = waiter
        waiter = nil
        lock.unlock()
        w?.resume(with: value)
    }

    func wait() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            lock.lock()
            if let result {
                lock.unlock()
                c.resume(with: result)
            } else {
                waiter = c
                lock.unlock()
            }
        }
    }
}

// MARK: - Voice-over

/// Microphone → CAF with `AVAudioEngine`, reporting a 0…1 level for the meter.
final class VoiceOverRecorder: Recorder {
    var onLevel: ((Double) -> Void)?
    /// nil: the system's input device.
    var microphoneID: String?
    private(set) var latency = 0.0
    private let engine = AVAudioEngine()
    private var file: AVAudioFile?

    func prepare() async throws { try await CapturePermission.require(.audio) }

    func start(to url: URL) async throws {
        let input = engine.inputNode
        if let microphoneID { try CaptureDevices.use(microphoneID, for: input) }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw FolioError("There’s no microphone to record from.") }
        let file = try AVAudioFile(
            forWriting: url, settings: format.settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        self.file = file
        input.installTap(onBus: 0, bufferSize: 2048, format: format, block: Self.tap(writing: file, level: onLevel))
        let engine = UncheckedSendable(engine)
        try await offPool { try engine.value.start() }
        latency = input.presentationLatency
    }

    func stop() async throws {
        engine.inputNode.removeTap(onBus: 0)
        let engine = UncheckedSendable(engine)
        try await offPool { engine.value.stop() }
        file?.close()
        file = nil
    }

    /// Built outside the main actor: the engine calls it on its own audio thread.
    nonisolated private static func tap(writing file: AVAudioFile, level: ((Double) -> Void)?) -> AVAudioNodeTapBlock {
        let file = UncheckedSendable(file), level = UncheckedSendable(level)
        return { buffer, _ in
            try? file.value.write(from: buffer)
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
            let value = LevelMeter.level(rms: (sum / Float(buffer.frameLength)).squareRoot())
            Task { @MainActor in level.value?(value) }
        }
    }
}

nonisolated enum LevelMeter {
    /// RMS → 0…1 on a −60…0 dB scale, which is how loudness feels on a meter.
    static func level(rms: Float) -> Double {
        guard rms > 0 else { return 0 }
        let db = 20 * log10(Double(rms))
        return min(1, max(0, (db + 60) / 60))
    }
}

// MARK: - Camera

/// The chosen (or default) camera and microphone, when allowed → QuickTime movie.
final class CameraRecorder: Recorder {
    var cameraID: String?
    var microphoneID: String?
    let latency = 0.0
    private let session = AVCaptureSession()
    private let output = AVCaptureMovieFileOutput()
    private let delegate = MovieDelegate()

    func prepare() async throws {
        try await CapturePermission.require(.video)
        guard let camera = CaptureDevices.device(cameraID, .video) else { throw FolioError("There’s no camera to record from.") }
        let mic = await CapturePermission.allowed(.audio) ? CaptureDevices.device(microphoneID, .audio) : nil
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .high
        session.addInput(try AVCaptureDeviceInput(device: camera))
        if let mic, let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) { session.addInput(input) }
        guard session.canAddOutput(output) else { throw FolioError("The camera can’t record a movie right now.") }
        session.addOutput(output)
    }

    func start(to url: URL) async throws {
        let session = UncheckedSendable(session)
        try await offPool { session.value.startRunning() }
        output.startRecording(to: url, recordingDelegate: delegate)
    }

    func stop() async throws {
        output.stopRecording()
        try await delegate.done.wait()
        let session = UncheckedSendable(session)
        try await offPool { session.value.stopRunning() }
    }
}

nonisolated private final class MovieDelegate: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    let done = OneShot()
    func fileOutput(
        _ output: AVCaptureFileOutput, didFinishRecordingTo url: URL, from connections: [AVCaptureConnection], error: (any Error)?
    ) {
        // A stop can report an error even though the file finished fine.
        let finished = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? (error == nil)
        done.resolve(finished ? .success(()) : .failure(error ?? FolioError("The camera recording didn’t finish.")))
    }
}

// MARK: - Screen

/// A display or window chosen in the system picker → HEVC movie with ScreenCaptureKit, with
/// system audio and the microphone when asked for.
final class ScreenRecorder: Recorder {
    var showsCursor = true
    var capturesSystemAudio = true
    var capturesMicrophone = false
    var microphoneID: String?
    /// Drag out part of a display instead of picking a display or window.
    var selectsArea = false
    let latency = 0.0
    /// The recorded rectangle in global display points, for the pointer log.
    private(set) var area = CGRect.zero
    private var filter: SCContentFilter?
    /// The dragged-out part of the display, in its own points (top-left origin).
    private var sourceRect: CGRect?
    private var stream: SCStream?
    private let delegate = StreamDelegate()

    func prepare() async throws {
        if capturesMicrophone { try await CapturePermission.require(.audio) }
        if selectsArea { return try await prepareArea() }
        let filter = try await ScreenPicker.pick()
        self.filter = filter
        area = filter.contentRect
    }

    /// The area picker, then that display from ScreenCaptureKit (which asks for Screen Recording permission).
    private func prepareArea() async throws {
        let (selection, screen) = try await AreaPicker.pick()
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) } catch {
            throw Self.plain(error)
        }
        guard let display = content.displays.first(where: { $0.displayID == number }) else {
            throw FolioError("That display isn’t available to record.")
        }
        filter = SCContentFilter(display: display, excludingWindows: [])
        sourceRect = ScreenArea.sourceRect(selection, screen: screen.frame)
        area = ScreenArea.global(selection, mainHeight: NSScreen.screens.first?.frame.height ?? screen.frame.maxY)
    }

    func start(to url: URL) async throws {
        guard let filter else { throw CancellationError() }
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        // Even pixel sizes: HEVC's 4:2:0 picture needs them.
        config.width = Int(area.width * scale) & ~1
        config.height = Int(area.height * scale) & ~1
        if let sourceRect { config.sourceRect = sourceRect }
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.showsCursor = showsCursor
        config.capturesAudio = capturesSystemAudio
        config.excludesCurrentProcessAudio = true
        config.captureMicrophone = capturesMicrophone
        if let microphoneID { config.microphoneCaptureDeviceID = microphoneID }
        let stream = SCStream(filter: filter, configuration: config, delegate: delegate)
        let settings = SCRecordingOutputConfiguration()
        settings.outputURL = url
        settings.outputFileType = .mov
        settings.videoCodecType = .hevc
        do {
            try stream.addRecordingOutput(SCRecordingOutput(configuration: settings, delegate: delegate))
            try await stream.startCapture()
        } catch {
            throw Self.plain(error)
        }
        self.stream = stream
    }

    func stop() async throws {
        defer { ScreenPicker.finish() }
        guard let stream else { return }
        self.stream = nil
        try await stream.stopCapture()
        try await delegate.done.wait()
    }

    /// TCC refusals become the same kind of message as the microphone's.
    nonisolated static func plain(_ error: any Error) -> any Error {
        let e = error as NSError
        guard e.domain == SCStreamErrorDomain, e.code == SCStreamError.userDeclined.rawValue else { return error }
        return CapturePermission.denied("Screen & System Audio Recording")
    }
}

nonisolated private final class StreamDelegate: NSObject, SCStreamDelegate, SCRecordingOutputDelegate, @unchecked Sendable {
    let done = OneShot()
    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) { done.resolve(.success(())) }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        done.resolve(.failure(ScreenRecorder.plain(error)))
    }
    func stream(_ stream: SCStream, didStopWithError error: any Error) { done.resolve(.failure(ScreenRecorder.plain(error))) }
}

/// Converting a dragged-out area between AppKit's and ScreenCaptureKit's coordinates.
nonisolated enum ScreenArea {
    /// `selection` (AppKit global points, bottom-left origin) on the screen whose frame is `screen` → that
    /// display's own points, top-left origin: ScreenCaptureKit's `sourceRect`.
    static func sourceRect(_ selection: CGRect, screen: CGRect) -> CGRect {
        let r = selection.intersection(screen)
        return CGRect(x: r.minX - screen.minX, y: screen.maxY - r.maxY, width: r.width, height: r.height).integral
    }

    /// `selection` in global display points, top-left origin of the main screen (what the pointer log uses).
    static func global(_ selection: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: selection.minX, y: mainHeight - selection.maxY, width: selection.width, height: selection.height).integral
    }
}

/// A dimmed overlay on the screen under the pointer: drag out the area to record, Esc to cancel.
/// shortcut: one screen at a time (the one under the pointer); an area can't span displays anyway.
enum AreaPicker {
    static func pick() async throws -> (CGRect, NSScreen) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else {
            throw FolioError("There’s no screen to record.")
        }
        let window = AreaWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.sharingType = .none
        let view = AreaView(frame: CGRect(origin: .zero, size: screen.frame.size))
        window.contentView = view
        defer { window.orderOut(nil) }
        let local: CGRect? = await withCheckedContinuation { c in
            view.done = { c.resume(returning: $0) }
            window.setFrame(screen.frame, display: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            NSApp.activate()
        }
        guard let local else { throw CancellationError() }
        return (local.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY), screen)
    }

    private final class AreaWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    private final class AreaView: NSView {
        var done: ((CGRect?) -> Void)?
        private var start: CGPoint?
        private var selection: CGRect?

        override var acceptsFirstResponder: Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

        override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            let p = convert(event.locationInWindow, from: nil)
            selection = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            needsDisplay = true
        }

        override func mouseUp(with event: NSEvent) {
            // A click or a sliver isn't an area: keep waiting for a real drag.
            guard let selection, selection.width >= 32, selection.height >= 32 else { return }
            finish(selection)
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { finish(nil) } else { super.keyDown(with: event) }  // Esc
        }

        private func finish(_ rect: CGRect?) {
            let done = done
            self.done = nil
            done?(rect)
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.withAlphaComponent(0.35).setFill()
            bounds.fill()
            guard let selection else { return }
            NSColor.clear.setFill()
            selection.fill(using: .copy)
            NSColor.white.setStroke()
            NSBezierPath(rect: selection.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }
}

/// The system's own display-or-window picker. Choosing through it is also what lets macOS
/// skip the blanket Screen Recording prompt for this one recording.
nonisolated enum ScreenPicker {
    private static let observer = PickerObserver()

    @MainActor static func pick() async throws -> SCContentFilter {
        let picker = SCContentSharingPicker.shared
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleDisplay, .singleWindow]
        picker.defaultConfiguration = config
        picker.add(observer)
        picker.isActive = true
        defer { picker.remove(observer) }
        return try await withCheckedThrowingContinuation { c in
            observer.waiting(c)
            picker.present()
        }.value
    }

    @MainActor static func finish() { SCContentSharingPicker.shared.isActive = false }
}

nonisolated private final class PickerObserver: NSObject, SCContentSharingPickerObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<UncheckedSendable<SCContentFilter>, any Error>?

    func waiting(_ c: CheckedContinuation<UncheckedSendable<SCContentFilter>, any Error>) {
        lock.lock()
        waiter = c
        lock.unlock()
    }

    private func finish(_ result: Result<UncheckedSendable<SCContentFilter>, any Error>) {
        lock.lock()
        let w = waiter
        waiter = nil
        lock.unlock()
        w?.resume(with: result)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        finish(.success(UncheckedSendable(filter)))
    }
    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) { finish(.failure(CancellationError())) }
    func contentSharingPickerStartDidFailWithError(_ error: any Error) { finish(.failure(ScreenRecorder.plain(error))) }
}
