import AppKit
import FolioKit

/// Where the pointer was during a screen recording, saved as `Name.cursor.json` next to the
/// movie. Positions are points inside the recorded area, top-left origin; `t` is seconds
/// from the start of the movie. Later work can draw a smoothed, larger pointer from it;
/// today it drives `AutoZoom`.
///
/// ```json
/// { "version": 1, "area": { "width": 1512, "height": 982 },
///   "samples": [ { "t": 0.016, "x": 640, "y": 380 }, { "t": 1.2, "x": 702, "y": 391, "click": "left" } ] }
/// ```
nonisolated struct CursorLog: Codable, Equatable, Sendable {
    nonisolated struct Size: Codable, Equatable, Sendable {
        var width: Double
        var height: Double
    }

    nonisolated enum Click: String, Codable, Sendable {
        case left, right
    }

    nonisolated struct Sample: Codable, Equatable, Sendable {
        var t: Double
        var x: Double
        var y: Double
        var click: Click?
    }

    static let currentVersion = 1
    var version = currentVersion
    var area: Size
    var samples: [Sample] = []

    var clicks: [Sample] { samples.filter { $0.click != nil } }

    /// A position as fractions of the recorded area (0…1, top-left origin).
    func normalized(_ s: Sample) -> Vec2 {
        Vec2(x: area.width > 0 ? s.x / area.width : 0.5, y: area.height > 0 ? s.y / area.height : 0.5)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> CursorLog {
        let log = try JSONDecoder().decode(CursorLog.self, from: data)
        guard log.version <= currentVersion else {
            throw FolioError("This pointer log was made by a newer version of Folio.")
        }
        return log
    }

    /// The path with the shake taken out: each sample eases toward the real pointer with a
    /// time constant of `strength` × 0.25 s, so fast flicks stay readable instead of being
    /// smeared into curves (the common complaint about over-smoothed pointers). Clicks land
    /// exactly where they happened. `strength` 0 returns the samples unchanged.
    func smoothed(strength: Double) -> [Sample] {
        let tau = max(0, min(1, strength)) * 0.25
        guard tau > 0, var x = samples.first?.x, var y = samples.first?.y, var last = samples.first?.t else { return samples }
        return samples.map { s in
            let a = 1 - exp(-max(0, s.t - last) / tau)
            x += (s.x - x) * a
            y += (s.y - y) * a
            last = s.t
            if s.click != nil { (x, y) = (s.x, s.y) }
            return Sample(t: s.t, x: x, y: y, click: s.click)
        }
    }
}

/// Turns clicks into Screen Studio-style zoom keyframes for a clip showing the recording:
/// ease in on the first click of a burst, follow later clicks, hold, then ease back out.
/// Pure: the same log always gives the same keyframes. Assumes the recording fills the
/// canvas (same shape, Fit).
nonisolated enum AutoZoom {
    nonisolated struct Options: Equatable, Sendable {
        var scale = 1.8
        /// Seconds to zoom in, ending on the click.
        var lead = 0.5
        /// Seconds to stay zoomed after the last click of a burst.
        var hold = 1.5
        /// Seconds to zoom back out.
        var release = 0.6
    }

    /// Scale and position keyframes in clip time (0 is the start of the recording), on the
    /// project's frames. `trim` is how much of the recording's start the clip skips.
    static func keyframes(
        for log: CursorLog, options o: Options = Options(), trim: Time = .zero, rate: FrameRate
    ) -> (scale: Keyframed<Double>, position: Keyframed<Vec2>) {
        var scale = Keyframed(1.0)
        var position = Keyframed(Vec2.zero)
        let z = max(1, o.scale)

        // Bursts: a click that comes before the last zoom would have finished joins it.
        var bursts: [[CursorLog.Sample]] = []
        for click in log.clicks.sorted(by: { $0.t < $1.t }) {
            if let last = bursts.last?.last, click.t - o.lead <= last.t + o.hold + o.release {
                bursts[bursts.count - 1].append(click)
            } else {
                bursts.append([click])
            }
        }

        func at(_ seconds: Double) -> Time { rate.snap(max(.zero, Time(seconds: seconds) - trim)) }
        func offset(_ s: CursorLog.Sample) -> Vec2 {
            // Move the zoomed layer so the click sits in the middle, without showing an edge.
            let p = log.normalized(s), limit = (z - 1) / 2
            return Vec2(x: min(limit, max(-limit, (0.5 - p.x) * z)), y: min(limit, max(-limit, (0.5 - p.y) * z)))
        }

        for burst in bursts {
            guard let first = burst.first, let last = burst.last else { continue }
            scale.set(1, at: at(first.t - o.lead), interpolation: .easeInOut)
            position.set(.zero, at: at(first.t - o.lead), interpolation: .easeInOut)
            for click in burst {
                scale.set(z, at: at(click.t), interpolation: .easeInOut)
                position.set(offset(click), at: at(click.t), interpolation: .easeInOut)
            }
            scale.set(z, at: at(last.t + o.hold), interpolation: .easeInOut)
            position.set(offset(last), at: at(last.t + o.hold), interpolation: .easeInOut)
            scale.set(1, at: at(last.t + o.hold + o.release), interpolation: .easeInOut)
            position.set(.zero, at: at(last.t + o.hold + o.release), interpolation: .easeInOut)
        }
        return (scale, position)
    }
}

/// Records the pointer for a screen recording with global and local mouse monitors (neither
/// needs extra permission for mouse events). `area` is the recorded rectangle in global
/// display points, top-left origin, as ScreenCaptureKit reports it.
final class CursorRecorder {
    private var log: CursorLog
    private let origin: CGPoint
    private var monitors: [Any] = []
    private var start: TimeInterval = 0

    init(area: CGRect) {
        origin = area.origin
        log = CursorLog(area: .init(width: area.width, height: area.height))
    }

    func begin() {
        start = ProcessInfo.processInfo.systemUptime
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseDown, .rightMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.record($0) }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(
            matching: mask,
            handler: { [weak self] in
                self?.record($0); return $0
            })
        {
            monitors.append(m)
        }
    }

    /// Stops listening and saves the log next to `recording`.
    func finish(savingNextTo recording: URL) throws {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        try log.encoded().write(to: RecordingFiles.cursorLogURL(for: recording), options: .atomic)
    }

    var result: CursorLog { log }

    private func record(_ event: NSEvent) {
        let t = event.timestamp - start
        let click: CursorLog.Click? =
            switch event.type {
            case .leftMouseDown: .left
            case .rightMouseDown: .right
            default: nil
            }
        // About 60 samples a second is plenty; clicks are always kept.
        if click == nil, let last = log.samples.last, t - last.t < 1.0 / 60 { return }
        // AppKit's origin is the bottom left of the main screen; the log's is the top left.
        let p = NSEvent.mouseLocation
        let height = NSScreen.screens.first?.frame.height ?? 0
        log.samples.append(.init(t: max(0, t), x: p.x - origin.x, y: height - p.y - origin.y, click: click))
    }
}
