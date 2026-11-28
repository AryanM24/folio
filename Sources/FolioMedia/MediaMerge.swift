import AVFoundation
import FolioConvert
import FolioKit

/// Joins videos, or sounds, end to end for `media.merge`.
///
/// Fast path first: when every input has the same codecs, frame size and sound format, the
/// samples are copied as they are (`TimelineExport.concatenate`), which is lossless and about
/// as quick as copying the files. Anything else is laid end to end on a timeline, fitted to
/// the first clip's canvas, and encoded once, the way the Compress tool encodes.
nonisolated enum MediaMerge {
    enum Method: String, Sendable {
        /// Samples copied, nothing re-encoded.
        case passthrough
        case reencode
    }

    /// Writes the joined file next to the first input under a free name ("Merged.mov",
    /// "Merged 2.mov"…) and returns it. Inputs are never changed.
    static func merge(
        _ urls: [URL], progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> (
        url: URL, method: Method
    ) {
        guard urls.count > 1 else { throw FolioError("Choose at least two files to merge.") }
        var sources: [MediaSource] = []
        for url in urls { sources.append(try await MediaImport.source(for: url)) }
        let kinds = Set(sources.map(\.kind))
        guard kinds == [.video] || kinds == [.audio] else {
            throw FolioError("Merge videos with videos, or sounds with sounds.")
        }
        let isAudio = kinds == [.audio]

        // Videos only: the passthrough preset won't write sound-only M4A, so sounds take one AAC encode.
        if !isAudio, try await TimelineExport.canConcatenateLosslessly(urls) {
            let output = FolioTool.outputURL(nextTo: urls[0], name: "Merged", ext: outputExtension(for: urls[0]))
            try await TimelineExport.concatenate(urls, to: output, progress: progress)
            return (output, .passthrough)
        }

        var project = Project(editing: sources[0])
        let lane = isAudio ? 1 : 0
        for source in sources.dropFirst() {
            project.sources.append(source)
            try project.append([Clip(source: source, frameRate: project.frameRate)], track: project.tracks[lane].id)
        }
        let render = try await TimelineBuilder.build(project)
        let movie = TimelineMovie(render, project: project)
        let job: TimelineExportJob =
            isAudio
            ? .preset(.m4a)
            : .encode(
                EncodeSettings(
                    video: .init(codec: .hevc, maxFrameRate: 60, quality: 0.65), audio: .aac(bitrate: 256_000), fileType: .mp4))
        let output = FolioTool.outputURL(nextTo: urls[0], name: "Merged", ext: isAudio ? "m4a" : "mp4")
        try await TimelineExport.run(movie, job: job, to: output, progress: progress)
        return (output, .reencode)
    }

    /// A sample copy keeps the first file's container when AVFoundation can write it.
    static func outputExtension(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        return ["mov", "mp4", "m4v"].contains(ext) ? ext : "mov"
    }
}
