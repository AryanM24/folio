import FolioKit
import Foundation

/// Text-based cutting: `remove_words` takes the words an agent read in `get_transcript`
/// (by index or range), exact words to match, or a mode that finds fillers and stutters.
nonisolated extension VideoOps {
    /// The words as they play, transcribing any dialogue that has no transcript yet.
    static func playedWords(_ p: inout Project, language: String?, context: Context) async throws -> [TimelineWord] {
        let dialogue = p.dialogueSources
        let needed = spokenSources(p).filter { dialogue.contains($0.id) && p.transcript(for: $0.id) == nil }
        for (n, source) in needed.enumerated() {
            let locale = language.map(Locale.init(identifier:)) ?? .current
            p.setTranscript(
                try await Transcriber.transcribe(try readable(source), source: source.id, locale: locale) { _, f in
                    context.progress?((Double(n) + f) / Double(needed.count), "transcribing \(source.name)")
                })
        }
        return p.timelineWords()
    }

    /// Who is speaking, where the project knows: the label of the multicam microphone.
    static func speaker(of source: SourceID, in p: Project) -> String? {
        p.multicams?.flatMap(\.members).first { $0.source == source && $0.hasSound && $0.kind == .mic }?.label
    }

    static let wordOps: [String: OpHandler] = [
        "remove_words": OpHandler(keys: ["words", "matches", "mode", "include_like", "padding_s", "language"]) { a, p, context in
            let wanted = try a.string("mode") ?? "none"
            guard ["none", "fillers", "repeats", "both"].contains(wanted) else {
                throw a.fail("“mode” is fillers, repeats or both.")
            }
            let indices = try a.array("words")
            let matches = try a.array("matches")
            guard indices != nil || matches != nil || wanted != "none" else {
                throw a.fail("Give “words” (indices or [first, last] pairs from get_transcript), “matches”, or a “mode”.")
            }
            let words = try await playedWords(&p, language: try a.string("language"), context: context)
            guard !words.isEmpty else { throw a.fail("There's no transcribable speech on the timeline.") }

            var chosen = Set<Int>()
            var ignored: [Int] = []
            if let indices {
                let resolved = try WordSelection.resolve(indices, count: words.count)
                guard !resolved.selected.isEmpty else {
                    throw a.fail("None of those indices are in range 0...\(words.count - 1). Read get_transcript again.")
                }
                chosen.formUnion(resolved.selected)
                ignored = resolved.ignored
            }
            if let matches {
                let wanted = try Set(
                    matches.map {
                        guard let s = $0 as? String, !s.isEmpty else { throw a.fail("“matches” must be a list of words.") }
                        return FillerWords.normalized(s)
                    })
                let hits = words.indices.filter { wanted.contains(FillerWords.normalized(words[$0].text)) }
                guard !hits.isEmpty else { throw a.fail("No word on the timeline matched \(wanted.sorted().joined(separator: ", ")).") }
                chosen.formUnion(hits)
            }
            let asWords = words.map { Word(text: $0.text, range: $0.range) }
            if wanted == "fillers" || wanted == "both" {
                chosen.formUnion(FillerWords.indices(in: asWords, includeLike: try a.bool("include_like") ?? true))
            }
            if wanted == "repeats" || wanted == "both" { chosen.formUnion(RepeatedWords.find(in: words)) }

            let ranges = TranscriptEditing.ranges(of: words, selected: chosen)
            let pad = try a.double("padding_s", in: 0...0.5).map { Time(seconds: $0) } ?? Time(value: 1, timescale: 25)
            let beds = p.bedTracks
            let before = p.duration(excluding: beds)
            if !ranges.isEmpty { try p.cut(wordRanges: ranges, padding: pad, protecting: beds) }
            let preview = chosen.sorted().prefix(24).map { words[$0].text }.joined(separator: " ")
            var result: [String: Any] = [
                "removed_words": chosen.count, "removed_s": (before - p.duration(excluding: beds)).json,
                "removed_text": chosen.count > 24 ? preview + " …" : preview,
                "note": "Word indices have shifted: read get_transcript again before another remove_words.",
            ]
            if !ignored.isEmpty { result["ignored_indices"] = ignored.sorted() }
            if !beds.isEmpty { result["left_alone"] = p.tracks.filter { beds.contains($0.id) }.map(\.name) }
            return result
        }
    ]
}
