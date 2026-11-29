import AVFoundation
import FolioConvert
import FolioKit
public import Foundation

public nonisolated extension VideoAgent {
    /// Renders the project to `output`, first computing any analysis its clips ask for
    /// (voice isolation, EQ, reverse, stabilisation, background masks). Cancelling stops at
    /// the next frame and leaves no file. Never replaces an existing file.
    /// `output` `nil` writes next to the project, named after it.
    static func render(_ project: URL, to requested: URL?, request: Data, progress: Progress? = nil) async throws -> Data {
        let a = try AgentArgs.parse(request, context: "render")
        try a.only([
            "preset", "codec", "height", "resolution", "quality", "fps", "dynamic_range", "captions", "loudness_lufs", "range", "max_mb",
            "chapters",
        ])
        let started = ContinuousClock.now
        var p = try load(project)
        let plan = try VideoRender.plan(a, project: &p)
        let output = try renderOutput(project, requested: requested, plan: plan, project: p)

        try Task.checkCancellation()
        try await VideoRender.prepare(p) { progress?($0 * 0.1, "preparing: " + $1) }
        var warnings: [String] = []
        if let target = plan.loudness {
            let found = try await VideoRender.normalizeGain(p, target: target, ceiling: -1, context: nil) {
                progress?(0.1 + $0 * 0.1, "measuring loudness")
            }
            p.settings.masterGain = (p.settings.masterGain ?? 1) * AudioSettings.gain(decibels: found.gain)
            if !found.measured.integrated.isFinite { warnings.append("The mix is silent, so loudness wasn't changed.") }
        }
        let base = plan.loudness == nil ? 0.1 : 0.2

        var options = RenderOptions()
        options.analysis = CachedAnalysis()
        options.burnInCaptions = plan.captions == .burnIn
        let render = try await TimelineBuilder.build(p, options: options)
        if !render.pending.isEmpty { warnings.append("Rendered without: \(pendingNames(render.pending).joined(separator: ", ")).") }
        if !render.missing.isEmpty { warnings.append("\(render.missing.count) source file(s) are missing; their clips were left out.") }
        var movie = TimelineMovie(render, project: p)
        if plan.captions == .soft, let track = p.captions.first(where: \.isEnabled) {
            movie.subtitles = p.subtitleCues(track)
            movie.subtitleLanguage = track.language
        } else {
            movie.subtitles = []
        }
        if !plan.chapters { movie.chapters = [] }
        if let range = plan.range { movie.timeRange = range.cmTimeRange }
        let job = plan.job(renderSize: render.renderSize)
        try await TimelineExport.run(movie, job: job, to: output) { progress?(base + $0 * (0.99 - base), "rendering") }
        var sidecar: String?
        if plan.captions == .sidecar, let track = p.captions.first(where: \.isEnabled) {
            let srt = output.deletingPathExtension().appendingPathExtension("srt")
            try CaptionFiles.srt(p.subtitleCues(track)).write(to: srt, atomically: true, encoding: .utf8)
            sidecar = srt.path(percentEncoded: false)
        }
        progress?(1, "done")
        var info = try await probeInfo(output)
        info["project"] = project.path(percentEncoded: false)
        info["render_s"] = round3((ContinuousClock.now - started) / .seconds(1))
        info["warnings"] = warnings
        if let g = p.settings.masterGain { info["master_gain_db"] = finite(decibels(g)) }
        if let sidecar { info["captions_file"] = sidecar }
        return try encode(info)
    }
}

public nonisolated extension VideoAgent {
    /// The file a render with `request` would write: `requested`, or a new name next to the
    /// project. Throws if the extension doesn't suit the codec or the file exists.
    static func renderOutput(_ project: URL, requested: URL?, request: Data) throws -> URL {
        var p = try load(project)
        let plan = try VideoRender.plan(try AgentArgs.parse(request, context: "render"), project: &p)
        return try renderOutput(project, requested: requested, plan: plan, project: p)
    }

    fileprivate static func renderOutput(_ project: URL, requested: URL?, plan: VideoRender.Plan, project p: Project) throws -> URL {
        let ext = plan.job(renderSize: CGSize(width: p.settings.canvas.width, height: p.settings.canvas.height)).fileExtension
        let output =
            requested
            ?? FolioTool.unique(in: project.deletingLastPathComponent(), name: project.deletingPathExtension().lastPathComponent, ext: ext)
        guard
            output.pathExtension.lowercased() == ext
                || (["mov", "mp4", "m4v"].contains(ext) && ["mov", "mp4", "m4v"].contains(output.pathExtension.lowercased()))
        else {
            throw FolioError("This render makes a .\(ext) file; name the output “….\(ext)”.")
        }
        guard !FileManager.default.fileExists(atPath: output.path(percentEncoded: false)) else {
            throw FolioError("\(output.lastPathComponent) already exists. Pick a new name; Folio never replaces a file.")
        }
        return output
    }
}

/// The parts of a render: what to encode, and the analysis and loudness passes before it.
nonisolated enum VideoRender {
    enum Captions: String, CaseIterable { case burnIn, soft, sidecar, none }

    struct Plan {
        var preset: DeliveryPreset?
        var codec = EncodeSettings.Codec.hevc
        var height: Int?
        var resolution: ExportResolution?
        var quality = 0.7
        var fps: Double?
        var hdr: EncodeSettings.HDR?
        var captions = Captions.burnIn
        var chapters = true
        var loudness: Double?
        var range: TimeRange?
        var maxBytes: Int64?

        func job(renderSize: CGSize) -> TimelineExportJob {
            if let preset, hdr == nil, height == nil, resolution == nil {
                var job = preset.job(renderSize: renderSize)
                if case .encode(var s) = job, var v = s.video {
                    v.quality = quality
                    if let fps { v.maxFrameRate = fps }
                    s.video = v
                    s.maxBytes = maxBytes
                    job = .encode(s)
                }
                return job
            }
            var size = (Int(renderSize.width), Int(renderSize.height))
            // A named resolution already set the canvas, so the render is that size.
            if let height {
                size = DeliveryPreset.fit(
                    renderSize, into: (Int((Double(height) * renderSize.width / max(1, renderSize.height)).rounded()), height))
            }
            let master = codec == .proRes422 || codec == .proRes4444
            let video = EncodeSettings.Video(
                codec: hdr != nil && !master ? .hevc : codec, width: size.0, height: size.1, maxFrameRate: fps, quality: quality,
                tenBit: hdr != nil, hdr: hdr)
            var settings = EncodeSettings(video: video, audio: master ? .pcm : .aac(bitrate: 256_000), fileType: master ? .mov : .mp4)
            if !master { settings.maxBytes = maxBytes }
            return .encode(settings)
        }
    }

    static let presets: [String: DeliveryPreset] = [
        "youtube_4k": .youTube4K, "youtube_1080p": .youTube1080p, "vertical": .vertical, "square": .square, "portrait": .portrait,
        "x": .x, "gif": .gif, "audio_only": .audioOnly, "prores_master": .proResMaster,
    ]

    /// Reads the render request; sets the project's colour space for HDR and the preset's shape.
    static func plan(_ a: AgentArgs, project p: inout Project) throws -> Plan {
        var plan = Plan()
        if let name = try a.string("preset") {
            guard let preset = presets[name] else { throw a.fail("“preset” is one of: \(presets.keys.sorted().joined(separator: ", ")).") }
            plan.preset = preset
            if let aspect = preset.aspect, p.settings.canvas.aspect != aspect {
                p.settings.canvas = CanvasSize(aspect, shortEdge: min(p.settings.canvas.width, p.settings.canvas.height))
            }
        }
        if let codec = try a.string("codec") {
            let codecs: [String: EncodeSettings.Codec] = [
                "hevc": .hevc, "h265": .hevc, "h264": .h264, "prores_422": .proRes422, "prores_4444": .proRes4444,
            ]
            guard let c = codecs[codec] else { throw a.fail("“codec” is hevc (h265), h264, prores_422 or prores_4444.") }
            plan.codec = c
            plan.preset = nil
        }
        if let name = try a.string("resolution") {
            guard let r = ExportResolution(rawValue: name.lowercased()) else {
                throw a.fail("“resolution” is 720p, 1080p, 2k, 4k or match.")
            }
            guard try a.int("height") == nil else { throw a.fail("Give “resolution” or “height”, not both.") }
            guard plan.preset == nil else { throw a.fail("A “preset” sets its own size. Use “codec” with “resolution” instead.") }
            plan.resolution = r
            p.settings.canvas = r.canvas(for: p.settings.canvas)
        }
        if let h = try a.int("height") {
            guard (144...4320).contains(h) else { throw a.fail("“height” must be 144 to 4320.") }
            plan.height = h
        }
        if a.values["quality"] is String {
            let named = ["draft": 0.45, "standard": 0.6, "high": 0.75, "master": 0.9]
            guard let q = named[try a.requiredString("quality")] else { throw a.fail("“quality” is draft, standard, high, master or 0…1.") }
            plan.quality = q
        } else if let q = try a.double("quality", in: 0.1...1) {
            plan.quality = q
        }
        plan.fps = try a.double("fps", in: 1...120)
        switch try a.string("dynamic_range") ?? "sdr" {
        case "sdr": p.settings.colorSpace = p.settings.colorSpace.isHDR ? .rec709 : p.settings.colorSpace
        case "hdr_hlg":
            plan.hdr = .hlg
            p.settings.colorSpace = .rec2020HLG
        case "hdr_pq":
            plan.hdr = .pq
            p.settings.colorSpace = .rec2020PQ
        default: throw a.fail("“dynamic_range” is sdr, hdr_hlg or hdr_pq.")
        }
        if plan.hdr != nil {
            plan.preset = nil
            if try a.string("codec") == "h264" { throw a.fail("HDR needs “codec” hevc, prores_422 or prores_4444.") }
        }
        plan.captions = try a.choice("captions", Captions.self) ?? (p.captions.contains { $0.isEnabled && $0.burnIn } ? .burnIn : .none)
        plan.chapters = try a.bool("chapters") ?? true
        plan.loudness = try a.double("loudness_lufs", in: -40 ... -5)
        if let r = try a.numbers("range") {
            guard r.count == 2 else { throw a.fail("“range” is [start_s, end_s].") }
            plan.range = try VideoOps.range(r[0], r[1], a)
        }
        if let mb = try a.double("max_mb", in: 0.1...100_000) { plan.maxBytes = Int64(mb * 1_000_000) }
        return plan
    }

    /// Runs the analyses the project's clips need and the renderer reads from the cache.
    static func prepare(_ p: Project, progress: @escaping @Sendable (Double, String) -> Void) async throws {
        var jobs: [(String, () async throws -> Void)] = []
        var seen = Set<String>()
        func add(_ key: String, _ name: String, _ job: @escaping () async throws -> Void) {
            if seen.insert(key).inserted { jobs.append((name, job)) }
        }
        for clip in p.tracks.flatMap(\.clips) where clip.isEnabled {
            guard let source = clip.sourceID.flatMap(p.source), let url = try? VideoOps.readable(source) else { continue }
            if clip.retime.reversed { add("rev" + source.path, "reversing") { _ = try await Reverse.media(of: url) } }
            if clip.audio.isolateVoice { add("iso" + source.path, "isolating voice") { _ = try await VoiceIsolation.isolate(url) } }
            for kind in clip.effects.filter(\.isEnabled).map(\.kind) {
                switch kind {
                case .stabilize: add("stab" + source.path, "stabilizing") { _ = try await Stabilizer.motion(in: url) }
                case .removeBackground(let subject):
                    add("mask\(subject)" + source.path, "finding the subject") {
                        var parameters = Segmentation.Parameters()
                        parameters.subject = subject
                        _ = try await Segmentation.maskMovie(for: url, parameters: parameters)
                    }
                default: break
                }
            }
            // The sound's chain is isolation, then noise reduction, then EQ; each reads the one before.
            func isolated() -> URL { clip.audio.isolateVoice ? (VoiceIsolation.cachedFile(for: url) ?? url) : url }
            let strength = clip.audio.noiseReduction ?? 0
            if strength > 0 {
                add("nr\(clip.audio.isolateVoice)\(strength)" + source.path, "reducing noise") {
                    _ = try await SpectralDenoise.render(isolated(), strength: strength)
                }
            }
            if let eq = clip.audio.eq, !eq.isEmpty {
                add("eq\(clip.audio.isolateVoice)\(strength)\(eq)" + source.path, "equalizing") {
                    let cleaned = isolated()
                    let input = strength > 0 ? (SpectralDenoise.cachedFile(for: cleaned, strength: strength) ?? cleaned) : cleaned
                    _ = try await AudioEQ.render(input, eq: eq)
                }
            }
        }
        for (n, (name, job)) in jobs.enumerated() {
            progress(Double(n) / Double(jobs.count), name)
            try await job()
        }
        progress(1, "ready")
    }

    struct Normalization {
        var measured: Loudness.Measurement
        var gain: Double
    }

    /// The gain (dB) that brings the whole mix to `target` LUFS with its peak under `ceiling`.
    /// The mix is rendered to samples and metered, never written to disk.
    static func normalizeGain(
        _ p: Project, target: Double, ceiling: Double, context: VideoOps.Context?, progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Normalization {
        if context != nil { try await prepare(p) { f, _ in context?.progress?(f * 0.2, "preparing") } }
        var options = RenderOptions()
        options.analysis = CachedAnalysis()
        let render = try await TimelineBuilder.build(p, options: options)
        let report = progress ?? { f in context?.progress?(0.2 + f * 0.8, "measuring loudness") }
        let measured = try await measureMix(render, progress: report)
        return Normalization(measured: measured, gain: Loudness.normalizationGain(for: measured, target: target, ceiling: ceiling))
    }

    /// BS.1770 loudness of the timeline's mix (volumes, fades, ducking applied).
    static func measureMix(_ render: TimelineRender, progress: @escaping @Sendable (Double) -> Void) async throws -> Loudness.Measurement {
        let tracks = try await render.composition.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return Loudness.Measurement(integrated: -.infinity, peak: -.infinity) }
        let reader = try AVAssetReader(asset: render.composition)
        let output = AVAssetReaderAudioMixOutput(
            audioTracks: tracks,
            audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 2,
                AVSampleRateKey: Loudness.sampleRate,
            ])
        output.audioMix = render.audioMix
        reader.add(output)
        guard reader.startReading() else {
            throw FolioError("Couldn't read the mix: \(reader.error?.localizedDescription ?? "unknown error")")
        }
        var meter = Loudness.Meter(channels: 2)
        let expected = max(1, render.duration.seconds * Loudness.sampleRate * 2)
        var read = 0
        var copy: [Float] = []
        let pull = UncheckedSendable(output)
        while let buffer = try await offPool({ UncheckedSendable(pull.value.copyNextSampleBuffer()) }).value {
            if Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let block = buffer.dataBuffer else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            if copy.count < count { copy = [Float](repeating: 0, count: count) }
            copy.withUnsafeMutableBytes { bytes in
                guard let base = bytes.baseAddress,
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base) == noErr
                else { return }
                meter.add(UnsafeBufferPointer(start: base.assumingMemoryBound(to: Float.self), count: count))
            }
            read += count
            progress(min(1, Double(read) / expected))
        }
        if reader.status == .failed { throw FolioError("Couldn't read the mix: \(reader.error?.localizedDescription ?? "unknown error")") }
        return meter.measurement
    }
}
