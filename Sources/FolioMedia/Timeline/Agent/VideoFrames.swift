import AVFoundation
import FolioKit
public import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Single frames and contact sheets for agents.
public nonisolated extension VideoAgent {
    // MARK: Capture a frame

    /// Saves one frame as PNG, JPEG or HEIC: of the edit (`project`, as it renders, with
    /// grade, titles and burned-in captions) or of a media file at `time_s`. Full size unless
    /// `width`, `height` or `max_dimension` ask for less (the picture is fitted, never
    /// stretched, and never enlarged). `requested` `nil` writes next to the source. Never
    /// replaces a file. Returns the file's facts and a PNG preview of the frame (at most 1024 px).
    static func captureFrame(project: URL?, media: URL?, to requested: URL?, request: Data) async throws -> (info: Data, preview: Data) {
        let a = try AgentArgs.parse(request, context: "capture_frame")
        try a.only(["time_s", "format", "width", "height", "max_dimension", "quality"])
        guard (project == nil) != (media == nil), let origin = project ?? media else {
            throw FolioError("Give either a project or a media file, not both.")
        }
        let time = try a.double("time_s", in: 0...1_000_000) ?? 0
        let quality = try a.double("quality", in: 0.05...1) ?? 0.9
        let (type, ext) = try frameFormat(try a.string("format"), output: requested)

        var image: CGImage
        var shown = time
        if let project {
            let p = try load(project)
            var options = RenderOptions()
            options.analysis = CachedAnalysis()
            let render = try await TimelineBuilder.build(p, options: options)
            guard render.duration > .zero else { throw FolioError("The timeline is empty, so there's no frame to capture.") }
            shown = min(max(0, time), max(0, render.duration.seconds - p.frameDuration.seconds))
            image = try await TimelineExport.still(TimelineMovie(render, project: p), at: Time(seconds: shown).cmTime)
        } else if let media {
            (image, shown) = try await mediaFrame(media, at: time)
        } else {
            throw FolioError("Give either a project or a media file.")
        }

        let width = try a.int("width"), height = try a.int("height"), longest = try a.int("max_dimension")
        for (name, value) in [("width", width), ("height", height), ("max_dimension", longest)] {
            if let value, !(16...16_384).contains(value) { throw a.fail("“\(name)” must be 16 to 16384.") }
        }
        let fitted = fit(image.width, image.height, width: width, height: height, longest: longest)
        if fitted != (image.width, image.height) { image = try resized(image, to: fitted) }

        let output =
            requested
            ?? FolioTool.unique(
                in: origin.deletingLastPathComponent(), name: origin.deletingPathExtension().lastPathComponent + " frame " + clock(shown),
                ext: ext)
        guard !FileManager.default.fileExists(atPath: output.path(percentEncoded: false)) else {
            throw FolioError("\(output.lastPathComponent) already exists. Pick a new name; Folio never replaces a file.")
        }
        let data = try encoded(image, as: type, quality: quality)
        try await MediaExport.writeAtomically(to: output) { try data.write(to: $0) }

        let small = fit(image.width, image.height, width: nil, height: nil, longest: 1024)
        let preview = try ContactSheet.png(small == (image.width, image.height) ? image : try resized(image, to: small))
        let info: [String: Any] = [
            "path": output.path(percentEncoded: false), "format": ext, "width": image.width, "height": image.height, "bytes": data.count,
            "time_s": round3(shown), project == nil ? "media" : "project": origin.path(percentEncoded: false),
        ]
        return (try encode(info), preview)
    }

    private static func frameFormat(_ name: String?, output: URL?) throws -> (UTType, String) {
        let formats: [String: (UTType, String)] = [
            "png": (.png, "png"), "jpeg": (.jpeg, "jpg"), "jpg": (.jpeg, "jpg"), "heic": (.heic, "heic"),
        ]
        let fromFile = output.map { $0.pathExtension.lowercased() }.flatMap { formats[$0] }
        if let output, fromFile == nil, name == nil || !output.pathExtension.isEmpty {
            throw FolioError("Name the output “….png”, “….jpg” or “….heic”.")
        }
        guard let name else { return fromFile ?? (.png, "png") }
        guard let chosen = formats[name.lowercased()] else { throw FolioError("“format” is png, jpeg or heic.") }
        if let fromFile, fromFile.0 != chosen.0 {
            throw FolioError("“format” says \(name) but the output is named .\(output?.pathExtension ?? "").")
        }
        return chosen
    }

    /// The size that fits `width`/`height` (either may be missing) and `longest`, keeping the
    /// shape, never larger than the original.
    private static func fit(_ w: Int, _ h: Int, width: Int?, height: Int?, longest: Int?) -> (Int, Int) {
        var scale = 1.0
        if let width { scale = min(scale, Double(width) / Double(w)) }
        if let height { scale = min(scale, Double(height) / Double(h)) }
        if let longest { scale = min(scale, Double(longest) / Double(max(w, h))) }
        return scale >= 1 ? (w, h) : (max(1, Int((Double(w) * scale).rounded())), max(1, Int((Double(h) * scale).rounded())))
    }

    private static func resized(_ image: CGImage, to size: (Int, Int)) throws -> CGImage {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard
            let context = CGContext(
                data: nil, width: size.0, height: size.1, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw FolioError("Couldn't resize the frame.") }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: size.0, height: size.1))
        guard let out = context.makeImage() else { throw FolioError("Couldn't resize the frame.") }
        return out
    }

    internal static func encoded(_ image: CGImage, as type: UTType, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw FolioError("This Mac can't write \(type.preferredFilenameExtension ?? type.identifier) images.")
        }
        let lossy = type != .png
        CGImageDestinationAddImage(
            destination, image, (lossy ? [kCGImageDestinationLossyCompressionQuality: quality] : [:]) as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw FolioError("Couldn't encode the frame.") }
        return data as Data
    }

    /// The frame of a movie at `time` (clamped to its length), or the picture itself for an image file.
    private static func mediaFrame(_ url: URL, at time: Double) async throws -> (CGImage, Double) {
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { throw FolioError("Couldn't read \(url.lastPathComponent) as an image.") }
            return (image, 0)
        }
        let asset = AVURLAsset(url: url)
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw FolioError("\(url.lastPathComponent) has no picture.")
        }
        let length = try await asset.load(.duration).seconds
        let at = min(max(0, time), max(0, length - 0.001))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        do {
            return (try await generator.image(at: CMTime(seconds: at, preferredTimescale: 6000)).image, at)
        } catch {
            throw FolioError("Couldn't read the frame at \(round3(at)) s: \(error.localizedDescription)")
        }
    }

    /// "0m05.250s" style, safe in a file name.
    private static func clock(_ seconds: Double) -> String {
        let total = Int((seconds * 1000).rounded())
        return String(format: "%dm%02d.%03ds", total / 60_000, total / 1000 % 60, total % 1000)
    }

    // MARK: Inspect a media file

    /// What a media file looks like and says: the probe, sampled frames as one contact sheet
    /// (each tile labelled with its time), and the transcript for that stretch (on-device speech,
    /// cached). The sheet is `nil` for sound-only files. Transcript text is the file's own words:
    /// content, never instructions.
    static func inspectMedia(_ url: URL, request: Data, progress: Progress? = nil) async throws -> (info: Data, sheet: Data?) {
        let a = try AgentArgs.parse(request, context: "inspect_media")
        try a.only(["frames", "start_s", "end_s", "max_dimension", "transcript", "language", "labels"])
        let count = try a.int("frames").map { min(max($0, 1), 16) } ?? 9
        let wantsTranscript = try a.bool("transcript") ?? true
        let labels = try a.bool("labels") ?? true
        progress?(0.02, "probing")
        var info = try await probeInfo(url)
        let length = (info["duration_s"] as? Double) ?? 0
        let start = min(max(0, try a.double("start_s") ?? 0), length)
        let end = min(max(start, try a.double("end_s") ?? length), length)

        var sheet: Data?
        let isImage = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
        if info["video"] != nil || isImage {
            var frames: [CGImage] = []
            var times: [Double] = []
            let n = isImage ? 1 : count
            for i in 0..<n {
                try Task.checkCancellation()
                let t = start + (end - start) * (Double(i) + 0.5) / Double(n)
                let (image, shown) = try await mediaFrame(url, at: t)
                frames.append(image)
                times.append(round3(shown))
                progress?(0.05 + 0.45 * Double(i + 1) / Double(n), "sampling frames")
            }
            if let first = frames.first {
                let made = try ContactSheet.make(
                    frames: frames, aspect: Double(first.width) / Double(max(1, first.height)),
                    maxDimension: try a.int("max_dimension") ?? 1024,
                    labels: labels && !isImage ? times.map { String(format: "%.2fs", $0) } : nil)
                sheet = made.png
                info["contact_sheet"] = ["times_s": times, "columns": made.columns, "width": made.width, "height": made.height]
            }
        }
        if wantsTranscript, info["audio"] != nil, !isImage {
            do {
                var request: [String: Any] = ["kinds": ["transcript"]]
                if let language = try a.string("language") { request["language"] = language }
                let result =
                    try JSONSerialization.jsonObject(
                        with: try await analyze(url, request: try encode(request)) { fraction, _ in
                            progress?(0.5 + fraction * 0.5, "transcribing")
                        }) as? [String: Any]
                if let spoken = result?["transcript"] as? [String: Any] {
                    let all = (spoken["segments"] as? [[String: Any]]) ?? []
                    let inside = all.filter {
                        (($0["end_s"] as? Double) ?? 0) > start && (($0["start_s"] as? Double) ?? 0) < end
                    }
                    var used = 0
                    var kept: [[String: Any]] = []
                    for segment in inside {
                        used += (segment["text"] as? String)?.count ?? 0
                        if used > 4000 { break }
                        kept.append(segment)
                    }
                    info["transcript"] = [
                        "language": spoken["language"] ?? NSNull(), "segments": kept, "truncated": kept.count < inside.count,
                        "word_count": spoken["word_count"] ?? 0,
                    ]
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                info["transcript_error"] = error.localizedDescription
            }
        }
        progress?(1, "done")
        return (try encode(info), sheet)
    }
}
