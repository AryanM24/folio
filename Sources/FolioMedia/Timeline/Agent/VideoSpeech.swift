public import Foundation

public nonisolated extension VideoAgent {
    /// The voices of every speech provider, as `folio_video_voices` returns them.
    static func voices(request: Data) async throws -> Data {
        let args = try AgentArgs.parse(request)
        try args.only(["language", "query", "provider"])
        let found = await SpeechProviders.voices(
            language: try args.string("language"), query: try args.string("query"), provider: try args.string("provider"))
        let voices = found.map { v -> [String: Any] in
            var o: [String: Any] = ["id": v.id, "name": v.name, "language": v.language, "provider": v.provider]
            if let q = v.quality { o["quality"] = q }
            if let g = v.gender { o["gender"] = g }
            if v.isPersonal { o["personal"] = true }
            return o
        }
        return try encode(["count": voices.count, "voices": voices])
    }
}
