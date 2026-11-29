import AVFoundation
import FolioKit

/// A clip's EQ, rendered once into a 48 kHz CAF in the analysis cache (like Voice Isolation),
/// so playback and export read a plain file and a 20-minute mix costs nothing per frame.
/// The filters are RBJ cookbook biquads, run per channel in sequence.
nonisolated enum AudioEQ {
    static let sampleRate = 48_000.0

    static func cacheKey(_ url: URL, _ eq: [EQBand]) throws -> AnalysisCache.Key {
        try AnalysisCache.Key("eq", media: url, parameters: eq.map { "\($0.kind.rawValue):\($0.frequency):\($0.gain):\($0.q)" })
    }

    static func cachedFile(for url: URL, eq: [EQBand], cache: AnalysisCache = .shared) -> URL? {
        (try? cacheKey(url, eq)).flatMap { cache.existing($0, extension: "caf") }
    }

    /// `url`'s sound through `eq`, same length and timing.
    static func render(_ url: URL, eq: [EQBand], cache: AnalysisCache = .shared, progress: AnalysisProgress? = nil) async throws -> URL {
        try await cache.file(try cacheKey(url, eq), extension: "caf") { output in
            let channels = try await AudioReader.channelCount(url)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channels)) else {
                throw FolioError("Couldn't prepare the sound.")
            }
            let file = try AVAudioFile(forWriting: output, settings: format.settings)
            var filters = (0..<channels).map { _ in eq.map { Filter($0, sampleRate: sampleRate) } }
            try await AudioReader.read(url, sampleRate: sampleRate, channels: channels, progress: progress) { samples in
                let frames = samples.count / channels
                guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                    let data = buffer.floatChannelData
                else { return }
                for c in 0..<channels {
                    for i in 0..<frames {
                        var x = Double(samples[i * channels + c])
                        for f in filters[c].indices { x = filters[c][f].process(x) }
                        data[c][i] = Float(x)
                    }
                }
                buffer.frameLength = AVAudioFrameCount(frames)
                try file.write(from: buffer)
            }
        }
    }

    /// One band as a biquad (Robert Bristow-Johnson's Audio EQ Cookbook).
    struct Filter: Sendable {
        private var biquad: Loudness.Biquad

        init(_ band: EQBand, sampleRate: Double) {
            let w = 2 * Double.pi * min(band.frequency, sampleRate * 0.49) / sampleRate
            let cw = cos(w), alpha = sin(w) / (2 * max(0.05, band.q))
            let a = pow(10, band.gain / 40)
            var b0, b1, b2, a0, a1, a2: Double
            switch band.kind {
            case .peak:
                (b0, b1, b2) = (1 + alpha * a, -2 * cw, 1 - alpha * a)
                (a0, a1, a2) = (1 + alpha / a, -2 * cw, 1 - alpha / a)
            case .lowShelf:
                let s = 2 * a.squareRoot() * alpha
                (b0, b1, b2) = (a * ((a + 1) - (a - 1) * cw + s), 2 * a * ((a - 1) - (a + 1) * cw), a * ((a + 1) - (a - 1) * cw - s))
                (a0, a1, a2) = ((a + 1) + (a - 1) * cw + s, -2 * ((a - 1) + (a + 1) * cw), (a + 1) + (a - 1) * cw - s)
            case .highShelf:
                let s = 2 * a.squareRoot() * alpha
                (b0, b1, b2) = (a * ((a + 1) + (a - 1) * cw + s), -2 * a * ((a - 1) + (a + 1) * cw), a * ((a + 1) + (a - 1) * cw - s))
                (a0, a1, a2) = ((a + 1) - (a - 1) * cw + s, 2 * ((a - 1) - (a + 1) * cw), (a + 1) - (a - 1) * cw - s)
            case .highPass:
                (b0, b1, b2) = ((1 + cw) / 2, -(1 + cw), (1 + cw) / 2)
                (a0, a1, a2) = (1 + alpha, -2 * cw, 1 - alpha)
            case .lowPass:
                (b0, b1, b2) = ((1 - cw) / 2, 1 - cw, (1 - cw) / 2)
                (a0, a1, a2) = (1 + alpha, -2 * cw, 1 - alpha)
            }
            biquad = Loudness.Biquad(b: (b0 / a0, b1 / a0, b2 / a0), a: (a1 / a0, a2 / a0))
        }

        mutating func process(_ x: Double) -> Double { biquad.process(x) }
    }
}
