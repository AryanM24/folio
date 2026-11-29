import AVFoundation
import AppKit
import Testing

@testable import FolioMedia

nonisolated private let allowAll: VideoAgent.PathCheck = { path, _ in URL(filePath: path) }

/// A provider that "speaks" a tone, so the plug-in point is tested without a voice installed.
private struct BeepSpeech: SpeechProvider {
    let id = "beep"
    func voices() async -> [SpeechVoice] {
        [SpeechVoice(id: "beep:low", name: "Low Beep", language: "en-US", quality: "premium", gender: nil, provider: "beep")]
    }
    func canSpeak(_ request: SpeechRequest) async -> Bool { request.voice == "beep:low" }
    func synthesize(_ request: SpeechRequest, to url: URL) async throws {
        let folder = url.deletingLastPathComponent()
        let tone = try TestMedia.tone(in: folder, seconds: 0.5)
        try FileManager.default.moveItem(at: tone, to: url)
    }
}

@Suite("Text to speech", .timeLimit(.minutes(2)), .serialized)
struct SpeechTests {
    @Test("Voices filter by language prefix and query, best quality first")
    func filtering() {
        let voices = [
            SpeechVoice(id: "a", name: "Ada", language: "en-GB", quality: "default", gender: nil, provider: "x"),
            SpeechVoice(id: "b", name: "Ben", language: "en_US", quality: "premium", gender: nil, provider: "x"),
            SpeechVoice(id: "c", name: "Cleo", language: "fr-FR", quality: "enhanced", gender: nil, provider: "x"),
        ]
        #expect(SpeechVoices.filter(voices, language: "en", query: nil).map(\.id) == ["b", "a"])
        #expect(SpeechVoices.filter(voices, language: "en-GB", query: nil).map(\.id) == ["a"])
        #expect(SpeechVoices.filter(voices, language: nil, query: "cle").map(\.id) == ["c"])
        #expect(SpeechVoices.filter(voices, language: "e", query: nil).isEmpty)
    }

    @Test("The op renders through a plugged-in provider and lays the clip on a free audio track")
    func placed() async throws {
        SpeechProviders.all.append(BeepSpeech())
        defer { SpeechProviders.all.removeAll { $0.id == "beep" } }
        let folder = try TestMedia.folder()
        let base = try await MediaImport.source(for: try TestMedia.tone(in: folder, seconds: 2))
        var p = Project(editing: base)
        let text = "Line \(UUID().uuidString)"
        let results = try await VideoOps.apply(
            [["op": "text_to_speech", "text": text, "voice": "beep:low", "at": 0.5, "output": folder.appending(path: "line.caf").path]],
            to: &p, context: VideoOps.Context(check: allowAll, progress: nil))
        #expect(p.problems.isEmpty)
        // A1 already plays there, so the line got its own track.
        #expect(p.tracks.filter { $0.kind == .audio }.count == 2)
        let clip = try #require(p.tracks.last?.clips.first)
        #expect(clip.start == Time(seconds: 0.5))
        #expect(abs(clip.duration.seconds - 0.5) < 0.1)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "line.caf").path))
        #expect(results[0]["duration_s"] as? Double != nil)
        // Never replaces a file.
        await #expect(throws: (any Error).self) {
            try await VideoOps.apply(
                [["op": "text_to_speech", "text": text, "voice": "beep:low", "output": folder.appending(path: "line.caf").path]],
                to: &p, context: VideoOps.Context(check: allowAll, progress: nil))
        }
    }

    @Test("An empty line or an unknown voice is an error")
    func errors() async throws {
        await #expect(throws: (any Error).self) { try await TextToSpeech.render(SpeechRequest(text: "  ")) }
        await #expect(throws: (any Error).self) { try await TextToSpeech.render(SpeechRequest(text: "hi", voice: "no.such.voice")) }
    }

    @Test("The system voice speaks into a file")
    func system() async throws {
        guard await !SystemSpeech().voices().isEmpty else { return }
        let url = try await TextToSpeech.render(SpeechRequest(text: "Testing one two three \(Int.random(in: 0..<1000))", language: "en-US"))
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        #expect(duration > 0.5)
    }
}
