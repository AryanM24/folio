import AVFoundation
import Accelerate
import FolioKit

/// Spectral noise reduction for steady background noise (hiss, hum, fans, room tone): the
/// sound is cut into overlapping windows, each frequency's noise level is tracked as its
/// recent minimum, and every frequency is turned down by how far it sits above that floor.
///
/// Loudness-safe by construction: gains never exceed 1 (nothing is boosted), no make-up gain
/// is added, the most any frequency is turned down is `reduction` dB (so speech never goes
/// hollow), and gains fall back slowly so word endings aren't chopped. Rendered once into a
/// 48 kHz CAF in the analysis cache, like Voice Isolation, so playback reads a plain file.
nonisolated enum SpectralDenoise {
    static let sampleRate = 48_000.0

    struct Parameters: Codable, Equatable, Sendable {
        /// The most any frequency is turned down, in dB.
        var reduction = 12.0
        /// How far above the tracked floor counts as noise; larger takes more out.
        var overSubtraction = 1.5

        /// 0…1: 0.5 (the default) is a clear improvement that leaves speech natural.
        init(strength: Double = 0.5) {
            let s = min(1, max(0, strength))
            reduction = 3 + 21 * s
            overSubtraction = 1 + s
        }
    }

    static func cacheKey(_ url: URL, _ parameters: Parameters) throws -> AnalysisCache.Key {
        try AnalysisCache.Key("denoise-audio", media: url, parameters: ["\(parameters.reduction)", "\(parameters.overSubtraction)"])
    }

    static func cachedFile(for url: URL, strength: Double, cache: AnalysisCache = .shared) -> URL? {
        (try? cacheKey(url, Parameters(strength: strength))).flatMap { cache.existing($0, extension: "caf") }
    }

    /// `url`'s sound with the background noise reduced, same length and timing.
    static func render(_ url: URL, strength: Double, cache: AnalysisCache = .shared, progress: AnalysisProgress? = nil) async throws -> URL
    {
        let parameters = Parameters(strength: strength)
        return try await cache.file(try cacheKey(url, parameters), extension: "caf") { output in
            let channels = try await AudioReader.channelCount(url)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channels)) else {
                throw FolioError("Couldn't prepare the sound.")
            }
            let file = try AVAudioFile(forWriting: output, settings: format.settings)
            let denoisers = (0..<channels).map { _ in Denoiser(parameters) }
            func write(_ planes: [[Float]]) throws {
                let frames = planes[0].count
                guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                    let data = buffer.floatChannelData
                else { return }
                for c in 0..<channels { planes[c].withUnsafeBufferPointer { data[c].update(from: $0.baseAddress!, count: frames) } }
                buffer.frameLength = AVAudioFrameCount(frames)
                try file.write(from: buffer)
            }
            try await AudioReader.read(url, sampleRate: sampleRate, channels: channels, progress: progress) { samples in
                let frames = samples.count / channels
                guard frames > 0 else { return }
                try write(
                    (0..<channels).map { c in denoisers[c].process((0..<frames).map { samples[$0 * channels + c] }) })
            }
            try write(denoisers.map { $0.finish() })
        }
    }

    /// One channel's streaming denoiser. Feed it any chunk sizes; it returns the cleaned
    /// samples that are ready (the same count in total as went in, once `finish` is called).
    final class Denoiser: @unchecked Sendable {
        static let size = 2048
        static let hop = 512

        private let parameters: Parameters
        private let setup: FFTSetup
        private let log2n = vDSP_Length(log2(Double(Denoiser.size)))
        private let window: [Float]
        private let floorGain: Float
        /// The floor is the lowest of the last `pieces` stretches of `piece` frames (about 1.5 s),
        /// raised by `bias` because the lowest of many noisy averages sits under their mean.
        private let piece = 20
        private let pieces = 8
        private let bias: Float = 1.4
        private let warmUp = 12
        private let release: Float = 0.8

        private var pending: [Float]
        private var accumulator = [Float](repeating: 0, count: Denoiser.size)
        private var noise = [Float]()
        private var smoothed = [Float]()
        private var slow = [Float]()
        private var pieceMin = [Float]()
        private var history = [Float]()
        private var frames = 0
        private var gains = [Float]()
        private var discard = Denoiser.size - Denoiser.hop
        private var total = 0

        init(_ parameters: Parameters) {
            self.parameters = parameters
            setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
            window = (0..<Denoiser.size).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(Denoiser.size))) }
            floorGain = Float(pow(10, -parameters.reduction / 20))
            // The first frame starts before the sound so every sample is covered by four frames.
            pending = [Float](repeating: 0, count: Denoiser.size - Denoiser.hop)
        }

        deinit { vDSP_destroy_fftsetup(setup) }

        func process(_ chunk: [Float]) -> [Float] {
            total += chunk.count
            pending += chunk
            return drain()
        }

        func finish() -> [Float] {
            pending += [Float](repeating: 0, count: Denoiser.size)
            var out = drain()
            out.removeLast(max(0, min(out.count, emitted - total)))
            return out
        }

        private var emitted = 0

        private func drain() -> [Float] {
            var out: [Float] = []
            while pending.count >= Denoiser.size {
                var frame = [Float](repeating: 0, count: Denoiser.size)
                vDSP_vmul(pending, 1, window, 1, &frame, 1, vDSP_Length(Denoiser.size))
                pending.removeFirst(Denoiser.hop)
                let cleaned = clean(frame)
                for i in 0..<Denoiser.size { accumulator[i] += cleaned[i] * window[i] / 1.5 }
                var ready = Array(accumulator[0..<Denoiser.hop])
                accumulator.removeFirst(Denoiser.hop)
                accumulator += [Float](repeating: 0, count: Denoiser.hop)
                if discard > 0 {
                    let dropped = min(discard, ready.count)
                    discard -= dropped
                    ready.removeFirst(dropped)
                }
                emitted += ready.count
                out += ready
            }
            return out
        }

        /// One windowed frame through the gain.
        private func clean(_ frame: [Float]) -> [Float] {
            let n = Denoiser.size, half = n / 2
            var real = [Float](repeating: 0, count: half), imag = [Float](repeating: 0, count: half)
            var result = [Float](repeating: 0, count: n)
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    frame.withUnsafeBufferPointer { f in
                        f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                    // Packed output: bin 0 holds DC (real) and Nyquist (imag). Everything is 2× the DFT.
                    if noise.isEmpty {
                        noise = [Float](repeating: .greatestFiniteMagnitude, count: half + 1)
                        smoothed = [Float](repeating: 0, count: half + 1)
                        slow = [Float](repeating: 0, count: half + 1)
                        pieceMin = [Float](repeating: .greatestFiniteMagnitude, count: half + 1)
                        history = [Float](repeating: .greatestFiniteMagnitude, count: (half + 1) * pieces)
                        gains = [Float](repeating: 1, count: half + 1)
                    }
                    var gain = [Float](repeating: 1, count: half + 1)
                    for k in 0...half {
                        let (re, im): (Float, Float) =
                            k == 0 ? (r[0], 0) : k == half ? (i[0], 0) : (r[k], i[k])
                        let power = (re * re + im * im) / 4
                        smoothed[k] = smoothed[k] == 0 ? power : 0.5 * smoothed[k] + 0.5 * power
                        // The floor is tracked on a longer average, so chance dips in white noise don't set it.
                        // A plain running mean at first, so one chance-low frame can't become the floor.
                        slow[k] += (power - slow[k]) * max(0.1, 1 / Float(frames + 1))
                        if frames < warmUp {
                            noise[k] = bias * slow[k]
                        } else {
                            pieceMin[k] = min(pieceMin[k], slow[k])
                            noise[k] = bias * min(pieceMin[k], history[k * pieces..<(k + 1) * pieces].min() ?? pieceMin[k])
                        }
                        let ratio = Float(parameters.overSubtraction) * noise[k] / max(smoothed[k], 1e-12)
                        gain[k] = max(floorGain, min(1, 1 - ratio.squareRoot()))
                    }
                    frames += 1
                    if frames % piece == 0 {
                        for k in 0...half {
                            history[k * pieces + (frames / piece) % pieces] = pieceMin[k]
                            pieceMin[k] = .greatestFiniteMagnitude
                        }
                    }
                    // Quick to open, slow to close, and smooth across neighbours: no "musical noise".
                    var previous = gain[0]
                    for k in 0...half {
                        let around = (previous + gain[k] + gain[min(half, k + 1)]) / 3
                        previous = gain[k]
                        gains[k] = max(around, gains[k] * release)
                    }
                    r[0] *= gains[0]
                    i[0] *= gains[half]
                    for k in 1..<half {
                        r[k] *= gains[k]
                        i[k] *= gains[k]
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Inverse))
                    result.withUnsafeMutableBufferPointer { out in
                        out.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(half))
                        }
                    }
                }
            }
            var scale = Float(1) / Float(2 * n)
            vDSP_vsmul(result, 1, &scale, &result, 1, vDSP_Length(n))
            return result
        }
    }
}
