import AVFoundation
import AppKit
import FolioConvert
import FolioKit
import UniformTypeIdentifiers

/// What the export sheet asks for. Pure, so the job it makes is testable.
nonisolated struct ExportOptions: Equatable, Sendable {
    enum Target: Hashable, Sendable {
        case preset(DeliveryPreset)
        case custom
    }

    enum Captions: String, CaseIterable, Sendable {
        case none, burnIn, soft, sidecar
        var title: String {
            switch self {
            case .none: "None"
            case .burnIn: "Burned in"
            case .soft: "Subtitle track"
            case .sidecar: "SRT file"
            }
        }
    }

    var target = Target.preset(.youTube1080p)
    /// Custom settings.
    var codec = EncodeSettings.Codec.hevc
    /// Output height; `nil` keeps the canvas size.
    var height: Int?
    /// A named frame size for custom exports; the timeline renders at it.
    var resolution = ExportResolution.match
    /// HDR (HEVC or ProRes); `nil` is SDR.
    var hdr: EncodeSettings.HDR?
    var maxFrameRate: Double?
    var quality = 0.6
    /// Compress to fit `megabytes` (any H.264/HEVC target).
    var compressToSize = false
    var megabytes = 25.0
    var captions = Captions.burnIn
    var chapters = true
    /// Export at the preset’s shape (9:16 for Reels) when the canvas differs. The project keeps its own.
    var matchPresetShape = true

    static let heights = [2160, 1440, 1080, 720, 480]

    var preset: DeliveryPreset? { if case .preset(let p) = target { p } else { nil } }

    /// Compress-to-size only makes sense for the encoder path.
    func job(renderSize: CGSize) -> TimelineExportJob {
        var job: TimelineExportJob
        switch target {
        case .preset(let preset): job = preset.job(renderSize: renderSize)
        case .custom:
            let box = height.map { h in (width: Int((Double(h) * renderSize.width / max(1, renderSize.height)).rounded()), height: h) }
            let (w, h) = box.map { DeliveryPreset.fit(renderSize, into: $0) } ?? (Int(renderSize.width), Int(renderSize.height))
            let hdrCodec = codec == .hevc || codec.isMaster
            let video = EncodeSettings.Video(
                codec: codec, width: w, height: h, maxFrameRate: maxFrameRate, quality: quality, tenBit: hdr != nil && hdrCodec,
                hdr: hdrCodec ? hdr : nil)
            let audio: EncodeSettings.Audio = codec.isMaster ? .pcm : .aac(bitrate: 192_000)
            job = .encode(EncodeSettings(video: video, audio: audio, fileType: codec.isMaster || codec.keepsAlpha ? .mov : .mp4))
        }
        if compressToSize, case .encode(var settings) = job, settings.video?.codec.isMaster == false {
            settings.maxBytes = Int64(megabytes * 1_000_000)
            job = .encode(settings)
        }
        return job
    }

    var canCompress: Bool {
        switch target {
        case .preset(let p): p != .gif && p != .audioOnly && p != .proResMaster
        case .custom: codec.isMaster == false
        }
    }

    /// The project as it should render for this export: canvas shape and caption burn-in.
    func prepared(_ project: Project) -> Project {
        var p = project
        if matchPresetShape, let aspect = preset?.aspect, p.settings.canvas.aspect != aspect {
            let shortEdge = min(p.settings.canvas.width, p.settings.canvas.height)
            p.settings.canvas = CanvasSize(aspect, shortEdge: shortEdge)
        }
        if target == .custom {
            p.settings.canvas = resolution.canvas(for: p.settings.canvas)
            if hdr != nil, codec == .hevc || codec.isMaster { p.settings.colorSpace = hdr == .hlg ? .rec2020HLG : .rec2020PQ }
        }
        for i in p.captions.indices { p.captions[i].burnIn = captions == .burnIn }
        if chapters == false { p.markers.removeAll { $0.kind == .chapter } }
        return p
    }
}

extension TimelineEditor {
    var defaultExportName: String {
        fileURL?.deletingPathExtension().lastPathComponent
            ?? (project.sources.first.map { ($0.name as NSString).deletingPathExtension } ?? "Untitled")
    }

    /// Asks where to save, then queues the export. Returns the queued job, or `nil` if cancelled.
    func beginExport(_ options: ExportOptions) async -> ExportQueue.Job? {
        let project = options.prepared(store.project)
        let size = CGSize(width: project.settings.canvas.width, height: project.settings.canvas.height)
        let job = options.job(renderSize: size)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: job.fileExtension) ?? .movie]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = defaultExportName
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        let response = if let window { await panel.beginSheetModal(for: window) } else { panel.runModal() }
        guard response == .OK, let url = panel.url else { return nil }
        return export(project, job: job, options: options, to: url)
    }

    /// Queues a render of `project` at full size to `url`. Exports run one after another; a cancel
    /// or failure leaves no file.
    @discardableResult
    func export(_ project: Project, job: TimelineExportJob, options: ExportOptions, to url: URL) -> ExportQueue.Job {
        exportQueue.enqueue(title: url.lastPathComponent, output: url) { report in
            var renderOptions = RenderOptions()
            renderOptions.analysis = CachedAnalysis()
            renderOptions.burnInCaptions = options.captions == .burnIn
            let render = try await TimelineBuilder.build(project, options: renderOptions)
            var movie = TimelineMovie(render, project: project)
            if options.captions == .soft, let track = project.captions.first(where: \.isEnabled) {
                movie.subtitles = project.subtitleCues(track)
                movie.subtitleLanguage = track.language
            } else {
                movie.subtitles = []
            }
            try await TimelineExport.run(movie, job: job, to: url) { report($0, "rendering") }
            if options.captions == .sidecar, let track = project.captions.first(where: \.isEnabled) {
                let srt = url.deletingPathExtension().appendingPathExtension("srt")
                try CaptionFiles.srt(project.subtitleCues(track)).write(to: srt, atomically: true, encoding: .utf8)
            }
            return ExportQueue.Outcome()
        }
    }

    /// Called on the main actor whenever the queue changes.
    func exportQueueChanged() {
        exportJobs = exportQueue.jobs()
        if let done = exportJobs.last(where: { $0.status == .completed }) { lastExport = URL(filePath: done.output) }
    }

    /// Captions as an SRT or VTT file, without exporting the movie.
    func saveCaptions(vtt: Bool) {
        guard let track = project.captions.first else { return NSSound.beep() }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: vtt ? "vtt" : "srt") ?? .plainText]
        panel.nameFieldStringValue = defaultExportName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let cues = project.subtitleCues(track)
        do {
            try (vtt ? CaptionFiles.vtt(cues) : CaptionFiles.srt(cues)).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            report(error, title: "Couldn’t save the captions")
        }
    }
}

nonisolated extension EncodeSettings.Codec {
    /// ProRes: a mastering codec, never size-capped.
    var isMaster: Bool { self == .proRes422 || self == .proRes4444 }
    var keepsAlpha: Bool { self == .hevcWithAlpha || self == .proRes4444 }

    var title: String {
        switch self {
        case .hevc: "HEVC (H.265)"
        case .h264: "H.264"
        case .hevcWithAlpha: "HEVC with transparency"
        case .proRes422: "ProRes 422"
        case .proRes4444: "ProRes 4444"
        }
    }
}
