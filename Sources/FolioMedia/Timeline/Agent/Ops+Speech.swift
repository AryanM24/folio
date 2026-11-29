import FolioKit
import Foundation

/// Text to speech: the line is spoken on this Mac, rendered once into the analysis cache
/// (or a file the caller names) and laid on an audio track.
nonisolated extension VideoOps {
    static let speechOps: [String: OpHandler] = [
        "text_to_speech": OpHandler(keys: ["text", "voice", "language", "rate", "pitch", "volume", "at", "track", "name", "output"]) {
            a, p, context in
            var request = SpeechRequest(text: try a.requiredString("text"))
            request.voice = try a.string("voice")
            request.language = try a.string("language")
            if let r = try a.double("rate", in: 0.25...4) { request.rate = r }
            if let x = try a.double("pitch", in: 0.5...2) { request.pitch = x }
            if let v = try a.double("volume", in: 0...1) { request.volume = v }
            context.progress?(0, "speaking")
            var url = try await TextToSpeech.render(request)
            if let output = try a.string("output") {
                // The cache can be cleared; a file beside the project is the lasting copy. Never replaces one.
                let destination = try context.check(output, true)
                guard !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) else {
                    throw a.fail("\(destination.lastPathComponent) already exists. Pick a new name.")
                }
                try FileManager.default.copyItem(at: url, to: destination)
                url = destination
            }
            var source = try await MediaImport.source(for: url)
            if let name = try a.string("name") { source.name = name } else { source.name = "Speech: \(request.text.prefix(32))" }
            p.sources.append(source)
            let clip = Clip(source: source, range: nil, frameRate: p.frameRate)
            let wanted = try a.time("at").map(p.snap)
            let track =
                try a.has("track")
                ? trackID(a.values["track"], in: p) : audioTrack(freeAt: wanted, length: clip.duration, in: &p)
            let at = wanted ?? p.track(track)?.end ?? .zero
            let ids = try p.overwrite([clip], at: at, track: track)
            return [
                "source": source.id.description, "clips": ids.map(\.description), "duration_s": (source.duration ?? .zero).json,
                "file": url.path(percentEncoded: false),
            ]
        }
    ]

    /// The first audio track with nothing playing where a clip of `length` goes (at `time`, or
    /// at its end), or a new "Voice" track, so speech never replaces what's already there.
    static func audioTrack(freeAt time: Time?, length: Time, in p: inout Project) -> TrackID {
        for track in p.tracks where track.kind == .audio {
            let start = time ?? track.end
            if !track.clips.contains(where: { $0.range.overlaps(TimeRange(start: start, duration: length)) }) { return track.id }
        }
        return p.addTrack(.audio, name: "Voice")
    }
}
