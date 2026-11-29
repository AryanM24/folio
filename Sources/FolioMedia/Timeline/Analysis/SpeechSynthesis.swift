import AVFoundation
import FolioKit
import Foundation

/// One voice a provider can speak with.
nonisolated struct SpeechVoice: Codable, Equatable, Sendable {
    /// What a request names: unique across providers.
    var id: String
    var name: String
    /// BCP-47, e.g. "en-GB".
    var language: String
    /// `default`, `enhanced` or `premium`; `nil` when the provider has no tiers.
    var quality: String?
    var gender: String?
    var provider: String
    /// A voice the user recorded on this Mac (Personal Voice).
    var isPersonal = false
}

/// What to say, and how.
nonisolated struct SpeechRequest: Equatable, Sendable {
    var text: String
    /// A `SpeechVoice.id`; `nil` takes the provider's voice for `language`.
    var voice: String?
    var language: String?
    /// 1 is the voice's normal pace.
    var rate = 1.0
    /// 1 is the voice's normal pitch.
    var pitch = 1.0
    var volume = 1.0
}

/// A source of synthetic speech. `SystemSpeech` is the on-device one; a cloud voice or a
/// cloned voice plugs in by conforming and being added to `SpeechProviders.all`. Nothing in
/// the editor or the ops depends on which provider speaks.
nonisolated protocol SpeechProvider: Sendable {
    /// Short and stable: it prefixes voice ids and is part of the cache key.
    var id: String { get }
    func voices() async -> [SpeechVoice]
    /// Whether this provider can speak `request.voice` (or, with none, the language).
    func canSpeak(_ request: SpeechRequest) async -> Bool
    /// Writes the speech to a new audio file at `url` (CAF, WAV or AIFF by its extension).
    func synthesize(_ request: SpeechRequest, to url: URL) async throws
}

nonisolated enum SpeechProviders {
    /// Every provider, in the order they're asked. Append a provider here to add it.
    nonisolated(unsafe) static var all: [any SpeechProvider] = [SystemSpeech()]

    static func voices(language: String? = nil, query: String? = nil, provider: String? = nil) async -> [SpeechVoice] {
        var found: [SpeechVoice] = []
        for p in all where provider == nil || p.id == provider { found += await p.voices() }
        return SpeechVoices.filter(found, language: language, query: query)
    }

    static func provider(for request: SpeechRequest) async throws -> any SpeechProvider {
        for p in all where await p.canSpeak(request) { return p }
        throw FolioError(
            request.voice.map { "No voice “\($0)”. List them with folio_video_voices." }
                ?? "No voice speaks \(request.language ?? "this language"). List them with folio_video_voices.")
    }
}

nonisolated enum SpeechVoices {
    /// Voices in `language` (`en` matches `en-GB`; `en-GB` matches only that) whose name or
    /// id contains `query`, best quality first.
    static func filter(_ voices: [SpeechVoice], language: String?, query: String?) -> [SpeechVoice] {
        let rank = ["premium": 0, "enhanced": 1, "default": 2]
        return voices.filter { v in
            if let language, !language.isEmpty {
                let (want, have) = (language.lowercased(), v.language.lowercased().replacingOccurrences(of: "_", with: "-"))
                guard have == want || have.hasPrefix(want + "-") || have.split(separator: "-").first.map(String.init) == want else {
                    return false
                }
            }
            if let query, !query.isEmpty {
                return v.name.localizedCaseInsensitiveContains(query) || v.id.localizedCaseInsensitiveContains(query)
            }
            return true
        }
        .sorted { (rank[$0.quality ?? "default"] ?? 3, $0.name) < (rank[$1.quality ?? "default"] ?? 3, $1.name) }
    }
}

/// Speech rendered once into a CAF in the analysis cache (like voice isolation), keyed by
/// the words, the voice and the pacing, so saying the same line again is instant.
nonisolated enum TextToSpeech {
    static let maxCharacters = 20_000

    static func cacheKey(_ request: SpeechRequest, provider: String) -> AnalysisCache.Key {
        AnalysisCache.Key(
            "tts", fingerprint: Fingerprint(size: Int64(request.text.utf8.count), modified: 0),
            parameters: [
                provider, request.text, request.voice ?? "", request.language ?? "", "\(request.rate)", "\(request.pitch)",
                "\(request.volume)",
            ])
    }

    static func render(_ request: SpeechRequest, cache: AnalysisCache = .shared) async throws -> URL {
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw FolioError("There's nothing to say: “text” is empty.") }
        guard text.count <= maxCharacters else { throw FolioError("Text to speech takes at most \(maxCharacters) characters at a time.") }
        var request = request
        request.text = text
        let provider = try await SpeechProviders.provider(for: request)
        return try await cache.file(cacheKey(request, provider: provider.id), extension: "caf") { output in
            try await provider.synthesize(request, to: output)
        }
    }
}

/// The voices that ship with macOS, spoken on this Mac with `AVSpeechSynthesizer`.
/// Personal Voices appear once the user has allowed Folio to use them.
nonisolated struct SystemSpeech: SpeechProvider {
    let id = "system"

    func voices() async -> [SpeechVoice] {
        await MainActor.run {
            let personal = AVSpeechSynthesizer.personalVoiceAuthorizationStatus == .authorized
            return AVSpeechSynthesisVoice.speechVoices().compactMap { voice -> SpeechVoice? in
                let isPersonal = voice.voiceTraits.contains(.isPersonalVoice)
                if isPersonal && !personal { return nil }
                return SpeechVoice(
                    id: voice.identifier, name: voice.name, language: voice.language,
                    quality: ["default", "enhanced", "premium"][min(2, max(0, voice.quality.rawValue - 1))],
                    gender: voice.gender == .male ? "male" : voice.gender == .female ? "female" : nil,
                    provider: "system", isPersonal: isPersonal)
            }
        }
    }

    func canSpeak(_ request: SpeechRequest) async -> Bool {
        if let voice = request.voice { return await voices().contains { $0.id == voice } }
        let language = request.language
        return await MainActor.run {
            AVSpeechSynthesisVoice(language: language ?? AVSpeechSynthesisVoice.currentLanguageCode()) != nil
        }
    }

    func synthesize(_ request: SpeechRequest, to url: URL) async throws {
        try await Task { @MainActor in try await Self.write(request, to: url) }.value
    }

    /// `AVSpeechSynthesizer.write` hands over buffers until it sends an empty one.
    @MainActor private static func write(_ request: SpeechRequest, to url: URL) async throws {
        let utterance = AVSpeechUtterance(string: request.text)
        if let id = request.voice {
            guard let voice = AVSpeechSynthesisVoice(identifier: id) else { throw FolioError("No voice “\(id)”.") }
            utterance.voice = voice
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: request.language ?? AVSpeechSynthesisVoice.currentLanguageCode())
        }
        let normal = Double(AVSpeechUtteranceDefaultSpeechRate)
        utterance.rate = Float(
            min(Double(AVSpeechUtteranceMaximumSpeechRate), max(Double(AVSpeechUtteranceMinimumSpeechRate), normal * request.rate)))
        utterance.pitchMultiplier = Float(min(2, max(0.5, request.pitch)))
        utterance.volume = Float(min(1, max(0, request.volume)))

        let synthesizer = AVSpeechSynthesizer()
        let sink = SpeechSink(url: url)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            sink.done = done
            synthesizer.write(utterance) { buffer in
                sink.receive(buffer as? AVAudioPCMBuffer)
            }
            // A synthesizer that never answers (no voice installed) must not hang the edit.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(120))
                sink.finish(throwing: FolioError("The voice didn't answer."))
            }
        }
        withExtendedLifetime(synthesizer) {}
        guard sink.wrote else { throw FolioError("The voice produced no sound. Check that it's installed.") }
    }
}

/// Collects the synthesizer's buffers into a file; finishes once, on the empty buffer.
private nonisolated final class SpeechSink: @unchecked Sendable {
    let url: URL
    var done: CheckedContinuation<Void, any Error>?
    private(set) var wrote = false
    private var file: AVAudioFile?
    private let lock = NSLock()

    init(url: URL) { self.url = url }

    func receive(_ buffer: AVAudioPCMBuffer?) {
        lock.lock()
        defer { lock.unlock() }
        guard done != nil else { return }
        guard let buffer, buffer.frameLength > 0 else {
            finishLocked(throwing: nil)
            return
        }
        do {
            if file == nil {
                file = try AVAudioFile(
                    forWriting: url, settings: buffer.format.settings, commonFormat: buffer.format.commonFormat,
                    interleaved: buffer.format.isInterleaved)
            }
            try file?.write(from: buffer)
            wrote = true
        } catch {
            finishLocked(throwing: error)
        }
    }

    func finish(throwing error: (any Error)?) {
        lock.lock()
        defer { lock.unlock() }
        finishLocked(throwing: error)
    }

    private func finishLocked(throwing error: (any Error)?) {
        guard let continuation = done else { return }
        done = nil
        file = nil  // closes the file
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
    }
}
