import Foundation

// The parts of recording that need no hardware: where files go, what a recording session
// may do next, and how a finished recording lands in the project.

extension RecordingKind {
    /// Voice-overs are sound only; screen and camera are movies.
    nonisolated var fileExtension: String { self == .voiceOver ? "caf" : "mov" }

    nonisolated var fileTitle: String {
        switch self {
        case .voiceOver: "Voice-over"
        case .screen: "Screen recording"
        case .camera: "Camera"
        }
    }
}

/// Where recordings are saved: `~/Movies/Folio Recordings/`, one file per take, named by kind
/// and time the way Screenshot names its files.
nonisolated enum RecordingFiles {
    static var folder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Folio Recordings", isDirectory: true)
    }

    /// “Voice-over 2026-11-28 at 14.03.22”, in the user's time zone.
    static func name(for kind: RecordingKind, at date: Date, timeZone: TimeZone = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = timeZone
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(kind.fileTitle) \(format.string(from: date))"
    }

    /// A new file in `folder` (made if needed) that doesn't overwrite an earlier take:
    /// a second take in the same second gets “ 2”.
    static func newURL(for kind: RecordingKind, at date: Date = .now, in folder: URL = folder, timeZone: TimeZone = .current) throws -> URL
    {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = name(for: kind, at: date, timeZone: timeZone)
        var url = folder.appendingPathComponent(base).appendingPathExtension(kind.fileExtension)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: cursorLogURL(for: url).path) {
            url = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension(kind.fileExtension)
            n += 1
        }
        return url
    }

    /// The pointer log saved next to a screen recording: `Name.cursor.json`.
    static func cursorLogURL(for recording: URL) -> URL {
        recording.deletingPathExtension().appendingPathExtension("cursor.json")
    }
}

/// Takes that finished after their project's window closed, waiting in a small JSON file next to the
/// recordings until that project opens again and puts them in its media bin.
nonisolated enum PendingRecordings {
    struct Take: Codable, Equatable {
        var recording: String
        var project: String
    }

    static var file: URL { RecordingFiles.folder.appendingPathComponent(".pending.json") }

    static func load(_ file: URL) -> [Take] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Take].self, from: $0) } ?? []
    }

    static func add(_ recording: URL, for project: URL, file: URL = file) throws {
        let takes = load(file) + [Take(recording: recording.standardizedFileURL.path, project: project.standardizedFileURL.path)]
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(takes).write(to: file, options: .atomic)
    }

    /// The takes waiting for `project` whose files still exist, removed from the list.
    static func take(for project: URL, file: URL = file) -> [URL] {
        let takes = load(file)
        let path = project.standardizedFileURL.path
        guard takes.contains(where: { $0.project == path }) else { return [] }
        let rest = takes.filter { $0.project != path }
        if rest.isEmpty {
            try? FileManager.default.removeItem(at: file)
        } else {
            try? JSONEncoder().encode(rest).write(to: file, options: .atomic)
        }
        return takes.filter { $0.project == path && FileManager.default.fileExists(atPath: $0.recording) }
            .map { URL(fileURLWithPath: $0.recording) }
    }
}

/// One recording from “Record…” to the clip on the timeline. Pure, so the panel and the
/// tests share the rules: an event that doesn't fit the current state is ignored.
nonisolated enum CaptureState: Equatable, Sendable {
    /// The panel is open with its options; nothing is recording.
    case ready
    /// Counting down to the start; the number shown.
    case countdown(Int)
    case recording
    /// Stopped; the file is being closed and added to the project.
    case finishing
    /// Added to the project; the panel closes.
    case done
    case failed(String)

    enum Event: Equatable, Sendable {
        case start(countdown: Int)
        case tick
        case stop
        case finished
        case failed(String)
        case cancel
    }

    var isBusy: Bool {
        switch self {
        case .countdown, .recording, .finishing: true
        default: false
        }
    }

    mutating func handle(_ event: Event) {
        switch (self, event) {
        case (.ready, .start(let n)), (.failed, .start(let n)):
            self = n > 0 ? .countdown(n) : .recording
        case (.countdown(let n), .tick):
            self = n > 1 ? .countdown(n - 1) : .recording
        case (.countdown, .cancel):
            self = .ready
        case (.recording, .stop):
            self = .finishing
        case (.finishing, .finished):
            self = .done
        case (.ready, .failed(let m)), (.countdown, .failed(let m)), (.recording, .failed(let m)), (.finishing, .failed(let m)):
            self = .failed(m)
        default:
            break
        }
    }
}

/// How late the microphone hears things: sound made at the playhead reaches the file
/// that much later, so the clip skips it to line up with the picture.
nonisolated enum RecordingLatency {
    /// The reported input latency, snapped to the project's frames. Never negative,
    /// and at most half a second, so a bogus device report can't eat the take.
    static func trim(inputLatency: Double, rate: FrameRate) -> Time {
        let seconds = min(max(0, inputLatency), 0.5)
        return rate.snap(Time(seconds: seconds))
    }
}

extension Project {
    /// Adds a finished recording as a source and a clip at `time`, and returns the clip:
    /// - voice-over: onto the first unlocked audio track that's empty there, or a new audio
    ///   track, so nothing already edited moves;
    /// - screen: inserted into the main storyline, pushing later clips along;
    /// - camera: a round bubble in the lower right when there's picture under the playhead,
    ///   otherwise inserted into the main storyline like a screen recording.
    /// `trim` is cut from the recording's start (input latency).
    @discardableResult
    nonisolated mutating func placeRecording(_ source: MediaSource, kind: RecordingKind, at time: Time, trim: Time = .zero) throws -> ClipID
    {
        sources.append(source)
        let length = source.duration ?? .zero
        let skip = min(max(.zero, trim), max(.zero, length - frameRate.frameDuration))
        let clip = Clip(source: source, range: TimeRange(start: skip, duration: length - skip), frameRate: frameRate)
        let at = frameRate.snap(max(.zero, time))
        let span = TimeRange(start: at, duration: clip.duration)

        func freeTrack(_ kind: Track.Kind, from first: Int) -> TrackID? {
            tracks.indices.first { t in
                t >= first && tracks[t].kind == kind && !tracks[t].isLocked
                    && !tracks[t].clips.contains { TimeRange(start: $0.start, duration: $0.duration).overlaps(span) }
            }.map { tracks[$0].id }
        }

        let placed: [ClipID]
        switch kind {
        case .voiceOver:
            placed = try overwrite([clip], at: at, track: freeTrack(.audio, from: 0) ?? addTrack(.audio))
        case .camera where tracks[0].clips.contains { $0.start <= at && $0.end > at }:
            var bubble = clip
            // Square up the picture so the ellipse is a circle.
            if let w = source.width, let h = source.height, w > 0, h > 0 {
                let side = Double(min(w, h))
                let x = (1 - side / Double(w)) / 2, y = (1 - side / Double(h)) / 2
                bubble.transform.crop = Keyframed(Insets(top: y, left: x, bottom: y, right: x))
            }
            bubble.transform.mask = .ellipse
            bubble.transform.scale = Keyframed(0.28)
            bubble.transform.position = Keyframed(Vec2(x: 0.38, y: 0.3))
            placed = try overwrite([bubble], at: at, track: freeTrack(.video, from: 1) ?? addTrack(.video))
        case .screen, .camera:
            placed = try insert([clip], at: at, track: tracks[0].id)
        }
        guard let id = placed.first else { throw EditError.clipNotFound }
        return id
    }
}
