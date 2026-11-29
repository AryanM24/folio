import AVFoundation
import CoreImage
import FolioKit
public import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// The video editor for agents: probe and analyse media, build and edit a `.folio-video`
/// project with batched ops, preview frames of the edit, and render it. Used by the `folio`
/// CLI and MCP server (`FolioAgent`), which check every path first.
///
/// Requests and results are JSON objects (`Data`), so this module's model types stay internal.
/// Times are seconds. Long calls report progress and stop at the next frame or buffer when
/// their task is cancelled. Nothing is ever loaded whole: media streams through
/// AVFoundation, and analyses are cached on disk by file fingerprint.
public nonisolated enum VideoAgent {
    /// Fraction 0…1 and what's happening.
    public typealias Progress = @Sendable (Double, String) -> Void
    /// Resolves and allows a path an op names (`write` for outputs). Throws to refuse it.
    public typealias PathCheck = @Sendable (_ path: String, _ write: Bool) throws -> URL

    public static let projectExtension = "folio-video"

    // MARK: Probe

    /// What a media file is: container, codecs, size, frame rate, colour (incl. Apple Log), sound.
    public static func probe(_ url: URL) async throws -> Data {
        try encode(try await probeInfo(url))
    }

    static func probeInfo(_ url: URL) async throws -> [String: Any] {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        var info: [String: Any] = [
            "path": url.path(percentEncoded: false), "container": url.pathExtension.lowercased(),
            "duration_s": round3(duration.seconds),
            "bytes": (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int) ?? 0,
        ]
        if let video = try await asset.loadTracks(withMediaType: .video).first {
            let (fps, size, transform, rate, descriptions) = try await video.load(
                .nominalFrameRate, .naturalSize, .preferredTransform, .estimatedDataRate, .formatDescriptions)
            let shown = CGRect(origin: .zero, size: size).applying(transform)
            var v: [String: Any] = [
                "width": Int(abs(shown.width).rounded()), "height": Int(abs(shown.height).rounded()), "fps": round3(Double(fps)),
                "bitrate": Int(rate),
            ]
            if let d = descriptions.first {
                v["codec"] = codecName(CMFormatDescriptionGetMediaSubType(d))
                let ext = { (key: CFString) in CMFormatDescriptionGetExtension(d, extensionKey: key) }
                let primaries = ext(kCMFormatDescriptionExtension_ColorPrimaries) as? String
                let transfer = ext(kCMFormatDescriptionExtension_TransferFunction) as? String
                let matrix = ext(kCMFormatDescriptionExtension_YCbCrMatrix) as? String
                let log = ext(kCMFormatDescriptionExtension_LogTransferFunction) as? String
                let bits = (ext(kCMFormatDescriptionExtension_BitsPerComponent) as? NSNumber)?.intValue
                let isLog = log == (kCMFormatDescriptionLogTransferFunction_AppleLog as String)
                let hdrTransfers = [
                    kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG, kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ,
                ]
                .map { $0 as String }
                var color: [String: Any] = ["hdr": transfer.map(hdrTransfers.contains) ?? false]
                color["primaries"] = primaries
                color["transfer"] = transfer
                color["matrix"] = matrix
                color["log"] = isLog ? "apple_log" : log
                v["color"] = color
                if let bits { v["bit_depth"] = bits }
                if isLog {
                    info["advice"] =
                        "Apple Log footage: Folio converts it to the project's colour space with a filmic roll-off (log_input conversion tone_mapped). Grade after that, or set conversion none and add a LUT made for Apple Log."
                }
            }
            info["video"] = v
        }
        if let audio = try await asset.loadTracks(withMediaType: .audio).first {
            let descriptions = try await audio.load(.formatDescriptions)
            var a: [String: Any] = [:]
            if let d = descriptions.first {
                a["codec"] = codecName(CMFormatDescriptionGetMediaSubType(d))
                if let basic = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
                    a["sample_rate"] = Int(basic.mSampleRate)
                    a["channels"] = Int(basic.mChannelsPerFrame)
                }
            }
            info["audio"] = a
        }
        return info
    }

    static func codecName(_ code: FourCharCode) -> String {
        let known: [FourCharCode: String] = [
            kCMVideoCodecType_HEVC: "hevc", kCMVideoCodecType_H264: "h264", kCMVideoCodecType_AppleProRes422: "prores_422",
            kCMVideoCodecType_AppleProRes422HQ: "prores_422_hq", kCMVideoCodecType_AppleProRes422LT: "prores_422_lt",
            kCMVideoCodecType_AppleProRes4444: "prores_4444", kCMVideoCodecType_AppleProResRAW: "prores_raw",
            kAudioFormatMPEG4AAC: "aac", kAudioFormatLinearPCM: "pcm", kAudioFormatAppleLossless: "alac",
        ]
        if let name = known[code] { return name }
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "\(code)"
    }

    // MARK: Analyze

    /// The inputs an editor needs before cutting a long take, all in the file's own time and
    /// cached by fingerprint: `scenes` (shot changes), `silence`, `loudness`, `transcript`
    /// (sentences, words on request), `beats` and `fillers`.
    public static func analyze(_ url: URL, request: Data, progress: Progress? = nil) async throws -> Data {
        let args = try AgentArgs.parse(request)
        try args.only([
            "kinds", "language", "silence_threshold_db", "silence_min_s", "scene_threshold", "words", "offset", "limit", "beats_per_bar",
        ])
        let kinds = try (args.array("kinds") ?? ["scenes", "silence", "loudness"]).map {
            guard let s = $0 as? String, ["scenes", "silence", "loudness", "transcript", "beats", "fillers"].contains(s) else {
                throw args.fail("“kinds” takes scenes, silence, loudness, transcript, beats, fillers.")
            }
            return s
        }
        var scene = SceneDetection.Parameters()
        if let t = try args.double("scene_threshold", in: 0.01...1) { scene.threshold = t }
        var silence = Silence.Parameters()
        if let t = try args.double("silence_threshold_db", in: -90...0) { silence.threshold = t }
        if let m = try args.double("silence_min_s", in: 0.05...60) { silence.minimumDuration = Time(seconds: m) }
        let (sceneParameters, silenceParameters) = (scene, silence)
        let beatsPerBar = try args.int("beats_per_bar") ?? 4
        let locale = try args.string("language").map(Locale.init(identifier:)) ?? .current
        let transcriptArgs = UncheckedSendable(args)
        // Speech, sound and picture passes read the file independently, so they run at once:
        // the wall time is the slowest pass, not the sum. One transcription serves both
        // transcript and fillers.
        let jobs = Array(Set(kinds.map { $0 == "fillers" ? "transcript" : $0 })).sorted()
        let fractions = Mutex([String: Double]())
        let report = { @Sendable (job: String, f: Double) in
            let overall = fractions.withLock {
                $0[job] = f
                return $0.values.reduce(0, +) / Double(jobs.count)
            }
            progress?(overall, job)
        }
        let wantsTranscript = kinds.contains("transcript"), wantsFillers = kinds.contains("fillers")
        var result: [String: Any] = ["path": url.path(percentEncoded: false)]
        try await withThrowingTaskGroup(of: UncheckedSendable<[String: Any]>.self) { group in
            for job in jobs {
                group.addTask {
                    let step: AnalysisProgress = { report(job, $0) }
                    var out: [String: Any] = [:]
                    switch job {
                    case "scenes":
                        let cuts = try await SceneDetection.cuts(in: url, parameters: sceneParameters, progress: step)
                        let end = try await AVURLAsset(url: url).load(.duration).seconds
                        let bounds = [0] + cuts.map(\.json) + [round3(end)]
                        out["scenes"] = ["cuts_s": cuts.map(\.json), "shots": zip(bounds, bounds.dropFirst()).map { [$0, $1] }]
                    case "silence":
                        let ranges = try await Silence.ranges(in: url, parameters: silenceParameters, progress: step)
                        out["silence"] = [
                            "ranges": ranges.map { [$0.start.json, $0.end.json] },
                            "total_s": round3(ranges.map(\.duration.seconds).reduce(0, +)), "threshold_db": silenceParameters.threshold,
                        ]
                    case "loudness":
                        let m = try await Loudness.measure(url, progress: step)
                        out["loudness"] = [
                            "integrated_lufs": finite(m.integrated), "peak_dbfs": finite(m.peak),
                            "gain_to_minus_14_db": round3(Loudness.normalizationGain(for: m)),
                        ]
                    case "transcript":
                        let transcript = try await Transcriber.transcribe(url, source: SourceID(), locale: locale) { _, f in step(f) }
                        if wantsFillers {
                            out["fillers"] = FillerWords.find(in: transcript).map {
                                ["text": $0.text, "start_s": $0.range.start.json, "end_s": $0.range.end.json]
                            }
                        }
                        if wantsTranscript { out["transcript"] = try transcriptJSON(transcript, args: transcriptArgs.value) }
                    default:
                        let onsets = try await BeatDetection.onsets(in: url, progress: step)
                        var beats: [String: Any] = ["times_s": onsets.map(\.time.json), "count": onsets.count]
                        if let grid = try await BeatDetection.grid(in: url, beatsPerBar: beatsPerBar) {
                            beats.merge(beatsJSON(grid)) { $1 }
                        }
                        out["beats"] = beats
                    }
                    return UncheckedSendable(out)
                }
            }
            for try await part in group { result.merge(part.value) { $1 } }
        }
        progress?(1, "done")
        return try encode(result)
    }

    /// Tempo, the beat grid with its strengths and position in the bar, and the downbeats (bar starts), in source time.
    static func beatsJSON(_ grid: BeatDetection.Grid, limit: Int = 5000) -> [String: Any] {
        [
            "tempo_bpm": (grid.tempo * 10).rounded() / 10, "tempo_confidence": round3(grid.confidence),
            "beats_per_bar": grid.beatsPerBar,
            "grid": grid.beats.prefix(limit).map { [$0.time.json, round3($0.strength), $0.inBar] as [Any] },
            "downbeats_s": grid.downbeats.prefix(limit).map(\.json),
        ]
    }

    /// Sentences (a pause of 0.7 s or 25 words also ends one), and words on request, paged.
    static func transcriptJSON(_ t: Transcript, args: AgentArgs) throws -> [String: Any] {
        var segments: [[String: Any]] = []
        var current: [Word] = []
        func flush() {
            guard let first = current.first, let last = current.last else { return }
            segments.append([
                "start_s": first.range.start.json, "end_s": last.range.end.json, "text": current.map(\.text).joined(separator: " "),
            ])
            current = []
        }
        for word in t.words {
            if let last = current.last, (word.range.start - last.range.end).seconds > 0.7 { flush() }
            current.append(word)
            if CueSplitter.endsSentence(word.text) || current.count >= 25 { flush() }
        }
        flush()
        var out: [String: Any] = ["language": t.locale, "word_count": t.words.count, "segments": segments]
        if try args.bool("words") == true {
            let offset = max(0, try args.int("offset") ?? 0), limit = min(5000, max(1, try args.int("limit") ?? 2000))
            let page = t.words.dropFirst(offset).prefix(limit)
            out["words"] = page.map { [$0.range.start.json, $0.range.end.json, $0.text] as [Any] }
            out["words_offset"] = offset
            if offset + page.count < t.words.count { out["next_offset"] = offset + page.count }
        }
        return out
    }

    // MARK: Projects

    /// Creates a project for `sources` (the first video's size and rate unless set), with the
    /// first one on the timeline. Refuses to replace an existing file.
    public static func create(_ project: URL, sources: [URL], request: Data) async throws -> Data {
        let args = try AgentArgs.parse(request)
        try args.only(["width", "height", "fps", "color_space", "place_first"])
        guard project.pathExtension == projectExtension else { throw FolioError("A project file must end in .\(projectExtension).") }
        guard !FileManager.default.fileExists(atPath: project.path(percentEncoded: false)) else {
            throw FolioError("\(project.lastPathComponent) already exists. Edit it with folio_video_edit, or pick a new name.")
        }
        var imported: [MediaSource] = []
        for url in sources { imported.append(try await MediaImport.source(for: url)) }
        var p: Project
        if let first = imported.first(where: { $0.kind == .video }) ?? imported.first, try args.bool("place_first") ?? true {
            p = Project(editing: first)
            p.sources = imported
        } else {
            p = Project()
            p.sources = imported
        }
        try VideoOps.applySettings(args, to: &p)
        try save(p, to: project)
        return try encode(describe(p, at: project))
    }

    /// `from` and `to` (seconds) keep only the clips that overlap that stretch; each clip's `index` stays its place on the track.
    public static func describe(_ project: URL, from: Double? = nil, to: Double? = nil) throws -> Data {
        var out = describe(try load(project), at: project)
        if from != nil || to != nil, var tracks = out["tracks"] as? [[String: Any]] {
            for i in tracks.indices {
                guard let clips = tracks[i]["clips"] as? [[String: Any]] else { continue }
                let kept = clips.filter { c in
                    (c["end_s"] as? Double ?? 0) > from ?? -.infinity && (c["start_s"] as? Double ?? 0) < to ?? .infinity
                }
                tracks[i]["clips"] = kept
                if kept.count < clips.count { tracks[i]["clips_shown"] = kept.count }
            }
            out["tracks"] = tracks
            out["window_s"] = [from ?? 0, to ?? (out["duration_s"] as? Double ?? 0)]
        }
        return try encode(out)
    }

    static func load(_ url: URL) throws -> Project {
        guard url.pathExtension == projectExtension else {
            throw FolioError("\(url.lastPathComponent) isn't a .\(projectExtension) project.")
        }
        guard let data = FileManager.default.contents(atPath: url.path(percentEncoded: false)) else {
            throw FolioError("No project at \(url.path(percentEncoded: false)). Create one with folio_video_project.")
        }
        return try ProjectFile.decode(data).rebased(onto: url.deletingLastPathComponent())
    }

    /// Written to a temporary file and moved into place, so a failed write never leaves half a project.
    static func save(_ project: Project, to url: URL) throws {
        try ProjectFile.encode(project).write(to: url, options: .atomic)
    }

    // MARK: Preview

    /// PNG frames of the edit as it will render (grade, effects, titles, captions), side by
    /// side when several times are given, so a grade or a cut can be checked by eye.
    public static func preview(_ project: URL, times: [Double], maxDimension: Int) async throws -> (png: Data, info: Data) {
        let p = try load(project)
        guard !times.isEmpty, times.count <= 12 else { throw FolioError("Give 1 to 12 times.") }
        var options = RenderOptions()
        options.analysis = CachedAnalysis()
        let render = try await TimelineBuilder.build(p, options: options)
        let movie = TimelineMovie(render, project: p)
        let end = render.duration.seconds
        var frames: [CGImage] = []
        for t in times {
            let at = min(max(0, t), max(0, end - p.frameDuration.seconds))
            frames.append(try await TimelineExport.still(movie, at: Time(seconds: at).cmTime))
        }
        let sheet = try ContactSheet.make(
            frames: frames, aspect: render.renderSize.width / max(1, render.renderSize.height), maxDimension: maxDimension)
        var info: [String: Any] = [
            "project": project.path(percentEncoded: false), "times_s": times, "width": sheet.width, "height": sheet.height,
            "columns": sheet.columns,
        ]
        if !render.pending.isEmpty { info["pending_analysis"] = pendingNames(render.pending) }
        return (sheet.png, try encode(info))
    }

    static func pendingNames(_ pending: Set<PendingAnalysis>) -> [String] {
        Set(
            pending.map { p -> String in
                switch p.kind {
                case .reverse: "reverse"
                case .voiceIsolation: "voice_isolation"
                case .noiseReduction: "noise_reduction"
                case .equalize: "eq"
                case .denoise: "denoise"
                case .stabilization: "stabilization"
                case .backgroundRemoval: "background_removal"
                }
            }
        ).sorted()
    }

    // MARK: JSON

    static func encode(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func round3(_ x: Double) -> Double { x.isFinite ? (x * 1000).rounded() / 1000 : 0 }

    /// JSON has no infinity: silence measures −∞ LUFS.
    static func finite(_ x: Double) -> Any { x.isFinite ? round3(x) : NSNull() }
}
