import AVFoundation
public import FolioKit
import Foundation
import UniformTypeIdentifiers

/// The subtitle tools for `folio_run`, the CLI and the app: give them one subtitles file (srt,
/// vtt or ass) and one or more movies, and each movie gets a copy with those subtitles, as a
/// track players can switch (`add`, no re-encode) or drawn into the picture (`burnIn`).
public nonisolated enum SubtitleTools {
    public static let all: [FolioTool] = [add, burnIn]

    static let inputTypes: [UTType] = [.movie, .srt, .webVTT, .ass]

    static let add = FolioTool(
        id: "subtitles.add", title: "Add Subtitles", subtitle: "Add an srt, vtt or ass file to a movie as a track, without re-encoding",
        symbol: "captions.bubble", inputTypes: inputTypes, minimumInputs: 2
    ) { inputs, _ in
        try await each(inputs) { subtitles, movie, output, fileType in
            try await SubtitleConverter.add(subtitles, to: movie, output: output, fileType: fileType)
        }
    }

    static let burnIn = FolioTool(
        id: "subtitles.burnIn", title: "Burn In Subtitles", subtitle: "Draw an srt, vtt or ass file into a movie's picture",
        symbol: "captions.bubble.fill", inputTypes: inputTypes, minimumInputs: 2
    ) { inputs, _ in
        try await each(inputs) { subtitles, movie, output, fileType in
            try await SubtitleConverter.burnIn(subtitles, into: movie, output: output, fileType: fileType)
        }
    }

    /// Splits the inputs into exactly one subtitles file and the movies, then writes
    /// "<movie> subtitled" next to each movie (mp4 stays mp4, everything else becomes mov).
    static func each(
        _ inputs: [URL], _ write: @Sendable (_ subtitles: URL, _ movie: URL, _ output: URL, _ fileType: AVFileType) async throws -> Void
    ) async throws -> [URL] {
        let subtitles = inputs.filter { Format.detect($0)?.family == .subtitle }
        let movies = inputs.filter { Format.detect($0)?.family != .subtitle }
        guard subtitles.count == 1, !movies.isEmpty else {
            throw ConvertError(.unsupportedInput, "Choose one subtitles file (srt, vtt or ass) and at least one movie.")
        }
        var outputs: [URL] = []
        for movie in movies {
            try Task.checkCancellation()
            let mp4 = ["mp4", "m4v"].contains(movie.pathExtension.lowercased())
            let ext = mp4 ? "mp4" : "mov"
            let output = FolioTool.outputURL(nextTo: movie, name: Format.stem(of: movie) + " subtitled", ext: ext)
            let temp = output.deletingLastPathComponent().appending(path: ".folio-\(UUID().uuidString).\(ext)")
            defer { try? FileManager.default.removeItem(at: temp) }
            try await write(subtitles[0], movie, temp, mp4 ? .mp4 : .mov)
            try FileManager.default.moveItem(at: temp, to: output)
            outputs.append(output)
        }
        return outputs
    }
}
