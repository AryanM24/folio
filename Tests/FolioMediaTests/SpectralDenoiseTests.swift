import AVFoundation
import AppKit
import Testing

@testable import FolioMedia

private func rms(_ x: ArraySlice<Float>) -> Double {
    (x.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, x.count))).squareRoot()
}

private func db(_ ratio: Double) -> Double { 20 * log10(ratio) }

/// Feeds `x` in uneven chunks.
private func run(_ d: SpectralDenoise.Denoiser, _ x: [Float]) -> [Float] {
    var out: [Float] = []
    var i = 0
    var n = 0
    while i < x.count {
        let size = [1, 777, 4096, 300][n % 4]
        out += d.process(Array(x[i..<min(x.count, i + size)]))
        i += size
        n += 1
    }
    return out + d.finish()
}

@Suite("Spectral noise reduction", .timeLimit(.minutes(1)))
struct SpectralDenoiseTests {
    private let rate = 48_000.0

    /// Seeded white noise in -1…1.
    private func noise(_ count: Int, amplitude: Float, seed: UInt64 = 7) -> [Float] {
        var state = seed
        return (0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return amplitude * (Float(state >> 40) / Float(1 << 23) - 1)
        }
    }

    @Test("With no reduction the sound comes back unchanged and just as long")
    func passThrough() {
        var parameters = SpectralDenoise.Parameters(strength: 0.5)
        parameters.reduction = 0
        let input = noise(20_000, amplitude: 0.5).enumerated().map { $0.element + 0.3 * Float(sin(Double($0.offset) * 0.05)) }
        let output = run(SpectralDenoise.Denoiser(parameters), input)
        #expect(output.count == input.count)
        let error = zip(input, output).map { abs($0 - $1) }.max() ?? 1
        #expect(error < 1e-3)
    }

    @Test("Steady noise drops while speech-level tones keep their loudness, and nothing is boosted")
    func reduces() {
        let second = Int(rate)
        let hiss = noise(second * 4, amplitude: 0.03)
        var input = hiss
        for i in second..<(second * 3) { input[i] += 0.3 * Float(sin(2 * Double.pi * 440 * Double(i) / rate)) }
        let output = run(SpectralDenoise.Denoiser(SpectralDenoise.Parameters(strength: 0.5)), input)
        #expect(output.count == input.count)
        // The last second is noise only: well down on the input.
        let tail = (second * 3 + 4000)..<(second * 4)
        #expect(db(rms(output[tail]) / rms(input[tail])) < -6)
        // The tone second keeps its level to within a dB and a half.
        let body = (second + 12_000)..<(second * 3 - 12_000)
        #expect(abs(db(rms(output[body]) / rms(input[body]))) < 1.5)
        // Loudness-safe: no new peaks.
        #expect((output.map { abs($0) }.max() ?? 0) <= (input.map { abs($0) }.max() ?? 0) * 1.05)
    }

    @Test("Strength maps to a bounded reduction")
    func strength() {
        #expect(SpectralDenoise.Parameters(strength: 0).reduction == 3)
        #expect(SpectralDenoise.Parameters(strength: 1).reduction == 24)
        #expect(SpectralDenoise.Parameters(strength: 9).reduction == 24)
        #expect(SpectralDenoise.Parameters(strength: -1).reduction == 3)
    }
}

@Suite("Noise reduction on clips", .timeLimit(.minutes(2)))
struct DenoiseAudioOpTests {
    private func noisyFile(in folder: URL) throws -> URL {
        let url = folder.appending(path: "noisy.wav")
        let rate = 48_000.0
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let frames = Int(4 * rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = buffer.frameCapacity
        let samples = try #require(buffer.floatChannelData?[0])
        var state: UInt64 = 11
        for i in 0..<frames {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let hiss = 0.03 * (Float(state >> 40) / Float(1 << 23) - 1)
            let t = Double(i) / rate
            samples[i] = hiss + (t > 1 && t < 3 ? 0.3 * Float(sin(2 * .pi * 440 * t)) : 0)
        }
        do {
            let file = try AVAudioFile(
                forWriting: url,
                settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                ])
            try file.write(from: buffer)
        }
        return url
    }

    nonisolated private func samples(_ url: URL) async throws -> [Float] {
        var out: [Float] = []
        try await AudioReader.read(url, sampleRate: 48_000, channels: 1) { out += $0 }
        return out
    }

    @Test("The op sets the clip's noise reduction; the file render keeps its length and lowers the hiss")
    func endToEnd() async throws {
        let folder = try TestMedia.folder()
        let url = try noisyFile(in: folder)
        let cache = AnalysisCache(root: folder.appending(path: "cache"))
        var p = Project(editing: try await MediaImport.source(for: url))
        let results = try await VideoOps.apply(
            [["op": "denoise_audio", "track": "A1", "strength": 0.6, "preset": "speech"]], to: &p,
            context: VideoOps.Context(check: { path, _ in URL(filePath: path) }, progress: nil))
        #expect(results[0]["clips"] as? Int == 1)
        let clip = try #require(p.tracks[1].clips.first)
        #expect(clip.audio.noiseReduction == 0.6)
        #expect(clip.audio.eq?.count == 2)

        // Not rendered yet: the builder says so, and uses the plain sound.
        var options = RenderOptions()
        options.analysis = CachedAnalysis(cache: cache)
        #expect(try await TimelineBuilder.build(p, options: options).pending.contains { $0.kind == .noiseReduction })

        let cleaned = try await SpectralDenoise.render(url, strength: 0.6, cache: cache)
        let (before, after) = (try await samples(url), try await samples(cleaned))
        #expect(abs(before.count - after.count) < 8)
        let quiet = 3 * 48_000 + 5000..<4 * 48_000 - 100
        #expect(rms(after[quiet]) < rms(before[quiet]) * 0.5)
        #expect(SpectralDenoise.cachedFile(for: url, strength: 0.6, cache: cache) == cleaned)
        #expect(try await TimelineBuilder.build(p, options: options).pending.contains { $0.kind == .noiseReduction } == false)

        // Off again, and bad arguments are errors.
        try await VideoOps.apply(
            [["op": "denoise_audio", "clip": clip.id.description, "strength": 0]], to: &p,
            context: VideoOps.Context(check: { path, _ in URL(filePath: path) }, progress: nil))
        #expect(p.tracks[1].clips[0].audio.noiseReduction == nil)
        await #expect(throws: (any Error).self) {
            try await VideoOps.apply(
                [["op": "denoise_audio", "track": "A1", "strength": 2]], to: &p,
                context: VideoOps.Context(check: { path, _ in URL(filePath: path) }, progress: nil))
        }
    }
}
