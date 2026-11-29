import FolioKit
import Foundation

/// ElevenLabs: speech, voice cloning, music, sound effects, voice changing and isolation answer
/// with the audio itself; dubbing is a job that's polled and then downloaded.
nonisolated struct ElevenLabsProvider: GenerationProvider {
    let id = GenerationProviderID.elevenlabs
    static let base = "https://api.elevenlabs.io/v1"

    private func request(_ path: String, key: String, method: String = "POST", body: Data? = nil, type: String? = nil) throws -> URLRequest
    {
        guard let url = URL(string: Self.base + path) else { throw FolioError("Bad ElevenLabs address.") }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        if let body {
            r.httpBody = body
            r.setValue(type ?? "application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private func id(_ voice: String?) throws -> String {
        guard let voice, voice.range(of: "^[A-Za-z0-9]{6,64}$", options: .regularExpression) != nil else {
            throw FolioError("“voice” must be an ElevenLabs voice id (generate_audio mode voices lists them).")
        }
        return voice
    }

    private func audio(_ data: Data, _ response: HTTPURLResponse) throws -> Started {
        guard !data.isEmpty else { throw FolioError("ElevenLabs returned no audio.") }
        let type = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        return .finished([.data(data, ext: type.contains("wav") ? "wav" : "mp3")])
    }

    func start(_ r: GenerationRequest, key: String, http: HTTP) async throws -> Started {
        func json(_ o: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: o) }
        func file(_ input: String) throws -> URL {
            guard let url = r.files[input]?.first else { throw FolioError("“\(input)” is required.") }
            return url
        }
        switch r.model.task {
        case .textToSpeech:
            let (d, resp) = try await http.send(
                try request(
                    "/text-to-speech/\(try id(r.voice))?output_format=mp3_44100_128", key: key,
                    body: try json(["text": r.text ?? "", "model_id": r.model.model])),
                secret: key)
            return try audio(d, resp)
        case .soundEffect:
            var o: [String: Any] = ["text": r.prompt ?? ""]
            if let d = r.duration { o["duration_seconds"] = d }
            let (d, resp) = try await http.send(try request("/sound-generation", key: key, body: try json(o)), secret: key)
            return try audio(d, resp)
        case .music:
            var o: [String: Any] = ["prompt": r.prompt ?? "", "model_id": r.model.model]
            if let d = r.duration { o["music_length_ms"] = Int(d * 1000) }
            let (d, resp) = try await http.send(try request("/music", key: key, body: try json(o)), secret: key)
            return try audio(d, resp)
        case .voiceIsolation:
            var form = Multipart()
            let f = try file("audio")
            form.file("audio", f.lastPathComponent, try RequestFiles.read(f))
            let (d, resp) = try await http.send(
                try request("/audio-isolation", key: key, body: form.body, type: form.contentType), secret: key)
            return try audio(d, resp)
        case .voiceChanger:
            var form = Multipart()
            let f = try file("audio")
            form.file("audio", f.lastPathComponent, try RequestFiles.read(f))
            form.field("model_id", r.model.model)
            let (d, resp) = try await http.send(
                try request(
                    "/speech-to-speech/\(try id(r.voice))?output_format=mp3_44100_128", key: key, body: form.body, type: form.contentType),
                secret: key)
            return try audio(d, resp)
        case .voiceClone:
            var form = Multipart()
            form.field("name", String((r.prompt ?? "Folio voice").prefix(80)))
            for f in r.files["audio"] ?? [] { form.file("files", f.lastPathComponent, try RequestFiles.read(f)) }
            let (d, _) = try await http.send(try request("/voices/add", key: key, body: form.body, type: form.contentType), secret: key)
            guard let voice = try http.json(d)["voice_id"] as? String else { throw FolioError("ElevenLabs didn't return a voice id.") }
            return .finished([.voice(voice)])
        case .dubbing:
            var form = Multipart()
            let f = try r.files["video"]?.first ?? file("audio")
            let language = r.language ?? ""
            guard language.range(of: "^[A-Za-z]{2,3}(-[A-Za-z]{2,4})?$", options: .regularExpression) != nil else {
                throw FolioError("“language” must be a language code such as es, de or pt-BR.")
            }
            form.file("file", f.lastPathComponent, try RequestFiles.read(f))
            form.field("target_lang", language)
            form.field("name", f.deletingPathExtension().lastPathComponent)
            let (d, _) = try await http.send(try request("/dubbing", key: key, body: form.body, type: form.contentType), secret: key)
            guard let jid = try http.json(d)["dubbing_id"] as? String, jid.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil
            else {
                throw FolioError("ElevenLabs didn't return a dubbing id.")
            }
            return .queued(RemoteJob(id: jid, info: ["language": language]))
        default:
            throw FolioError("ElevenLabs doesn't do \(r.model.task.rawValue).")
        }
    }

    func poll(_ job: RemoteJob, key: String, http: HTTP) async throws -> JobState {
        let (d, _) = try await http.send(try request("/dubbing/\(job.id)", key: key, method: "GET"), secret: key)
        let o = try http.json(d)
        switch o["status"] as? String {
        case "dubbed":
            guard let language = job.info["language"], let url = URL(string: Self.base + "/dubbing/\(job.id)/audio/\(language)") else {
                throw FolioError("Lost track of the dubbing job.")
            }
            return .done([.remote(url, authenticated: true)])
        case "failed": return .failed("ElevenLabs: \(String(((o["error"] as? String) ?? "dubbing failed").prefix(300)))")
        default: return .running(nil, "dubbing")
        }
    }

    func cancel(_ job: RemoteJob, key: String, http: HTTP) async {}

    /// The account's voices, for choosing one.
    static func voices(key: String, http: HTTP) async throws -> [[String: String]] {
        var r = URLRequest(url: URL(string: base + "/voices")!)
        r.setValue(key, forHTTPHeaderField: "xi-api-key")
        let (d, _) = try await http.send(r, secret: key)
        let list = try http.json(d)["voices"] as? [[String: Any]] ?? []
        return list.compactMap { v in
            guard let id = v["voice_id"] as? String, let name = v["name"] as? String else { return nil }
            return ["id": id, "name": name, "category": v["category"] as? String ?? ""]
        }
    }
}
