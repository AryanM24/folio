import FolioKit
public import Foundation

/// The transcript of a project's timeline, as an agent reads it before cutting by word.
public nonisolated extension VideoAgent {
    /// Every word the timeline plays, in playback order, with its index (what `remove_words`
    /// takes), timeline start and end in seconds, and the speaker where one is known (the
    /// label of a multicam microphone). Paged with `offset` and `limit`, or windowed with
    /// `from_s` and `to_s`. Sources without a transcript are transcribed on this Mac (cached)
    /// unless `transcribe` is false; the project file is not changed.
    static func timelineTranscript(
        _ project: URL, request: Data, check: @escaping PathCheck, progress: Progress? = nil
    ) async throws
        -> Data
    {
        let args = try AgentArgs.parse(request)
        try args.only(["offset", "limit", "from_s", "to_s", "language", "transcribe"])
        var p = try load(project)
        let words: [TimelineWord]
        if try args.bool("transcribe") ?? true {
            words = try await VideoOps.playedWords(
                &p, language: try args.string("language"), context: VideoOps.Context(check: check, progress: progress))
        } else {
            words = p.timelineWords()
        }
        let from = try args.double("from_s") ?? 0, to = try args.double("to_s") ?? .infinity
        let offset = max(0, try args.int("offset") ?? 0)
        let limit = min(2000, max(1, try args.int("limit") ?? 500))
        let window = words.indices.filter { words[$0].range.end.seconds > from && words[$0].range.start.seconds < to }
        let page = window.dropFirst(offset).prefix(limit)
        var out: [String: Any] = [
            "project": project.path(percentEncoded: false), "duration_s": p.duration.json, "word_count": words.count,
            "matched": window.count, "offset": offset,
            "words": page.map { i -> [String: Any] in
                let w = words[i]
                var o: [String: Any] = ["i": i, "start_s": w.range.start.json, "end_s": w.range.end.json, "text": w.text]
                if let s = VideoOps.speaker(of: w.source, in: p) { o["speaker"] = s }
                return o
            },
        ]
        if offset + page.count < window.count { out["next_offset"] = offset + page.count }
        if words.isEmpty { out["note"] = "No transcribed speech on the timeline." }
        return try encode(out)
    }
}
