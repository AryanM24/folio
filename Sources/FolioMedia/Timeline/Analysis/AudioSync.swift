import AVFoundation
import Accelerate
import Foundation

/// Lines up recordings of the same event: by the timecode the cameras stamped, or by
/// matching their sound. Sound is compared as a loudness envelope (100 values a second),
/// which survives different microphones, distances and sample rates; the offset is where
/// the envelopes' cross-correlation peaks, found with one FFT.
nonisolated enum AudioSync {
    static let rate = 100.0
    static let sampleRate = 8000.0
    private static let hop = Int(sampleRate / rate)

    /// How the offsets were found.
    enum Method: String, Sendable { case timecode, audio, pinned, master }

    struct Match: Equatable, Sendable {
        /// Where the other file's time zero falls on the reference file's clock, in seconds.
        var offset: Double
        /// 0…1: how much higher the best alignment scores than the best different one.
        var confidence: Double
    }

    /// Log loudness per 10 ms, with the mean removed, so only the shape of the sound is left.
    static func envelope(of url: URL, cache: AnalysisCache? = .shared, progress: AnalysisProgress? = nil) async throws -> [Float] {
        let compute: () async throws -> [Float] = {
            var out: [Float] = []
            var sum = 0.0, count = 0
            try await AudioReader.read(url, sampleRate: sampleRate, channels: 1, progress: progress) { samples in
                for s in samples {
                    sum += Double(s * s)
                    count += 1
                    if count == hop {
                        out.append(Float(log10(sum / Double(hop) + 1e-8)))
                        (sum, count) = (0, 0)
                    }
                }
            }
            return out
        }
        let raw: [Float]
        if let cache {
            raw = try await cache.value(try AnalysisCache.Key("syncenv", media: url), compute: compute)
        } else {
            raw = try await compute()
        }
        return centred(raw)
    }

    static func centred(_ values: [Float]) -> [Float] {
        guard !values.isEmpty else { return values }
        var mean: Float = 0
        vDSP_meanv(values, 1, &mean, vDSP_Length(values.count))
        return values.map { $0 - mean }
    }

    /// Where `other` starts on `reference`'s clock, searching at most `maxLag` seconds either
    /// way. `nil` when there's nothing to compare or no overlap in the window.
    static func match(_ other: [Float], to reference: [Float], maxLag: Double = 240) -> Match? {
        guard other.count > 10, reference.count > 10 else { return nil }
        let correlation = correlate(reference, other)
        // correlation[k] is the score of lag k - (other.count - 1) samples.
        let origin = other.count - 1
        let window = Int(maxLag * rate)
        let lo = max(0, origin - window), hi = min(correlation.count - 1, origin + window)
        guard lo < hi else { return nil }
        var best = lo
        for k in lo...hi where correlation[k] > correlation[best] { best = k }
        let peak = correlation[best]
        guard peak > 0 else { return Match(offset: Double(best - origin) / rate, confidence: 0) }
        // The runner-up is the best score outside half a second around the peak.
        let guardBand = Int(0.5 * rate)
        var second: Float = 0
        for k in lo...hi where abs(k - best) > guardBand { second = max(second, correlation[k]) }
        return Match(offset: Double(best - origin) / rate, confidence: Double(max(0, 1 - second / peak)))
    }

    /// Cross-correlation by FFT: result[k] = Σ a[t + k - (b.count - 1)] · b[t].
    static func correlate(_ a: [Float], _ b: [Float]) -> [Float] {
        let size = a.count + b.count - 1
        var n = 2
        while n < size { n *= 2 }
        let log2n = vDSP_Length(log2(Double(n)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }
        let half = n / 2

        func transform(_ x: [Float]) -> (real: [Float], imag: [Float]) {
            var padded = x + [Float](repeating: 0, count: n - x.count)
            var real = [Float](repeating: 0, count: half), imag = [Float](repeating: 0, count: half)
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    padded.withUnsafeMutableBytes { raw in
                        vDSP_ctoz(raw.baseAddress!.assumingMemoryBound(to: DSPComplex.self), 2, &split, 1, vDSP_Length(half))
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                }
            }
            return (real, imag)
        }

        let (ar, ai) = transform(a)
        var (br, bi) = transform(b)
        var cr = [Float](repeating: 0, count: half), ci = [Float](repeating: 0, count: half)
        // A · conj(B) bin by bin. Bin 0 packs DC and Nyquist, which are both real, as (real, imag).
        for k in 1..<half {
            cr[k] = ar[k] * br[k] + ai[k] * bi[k]
            ci[k] = ai[k] * br[k] - ar[k] * bi[k]
        }
        cr[0] = ar[0] * br[0]
        ci[0] = ai[0] * bi[0]
        br = []
        bi = []
        var out = [Float](repeating: 0, count: n)
        cr.withUnsafeMutableBufferPointer { r in
            ci.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Inverse))
                out.withUnsafeMutableBytes { raw in
                    vDSP_ztoc(&split, 1, raw.baseAddress!.assumingMemoryBound(to: DSPComplex.self), 2, vDSP_Length(half))
                }
            }
        }
        // out[j] is the circular correlation at lag j (negative lags wrap to the end).
        var result = [Float](repeating: 0, count: size)
        let negative = b.count - 1
        for k in 0..<size {
            let lag = k - negative
            result[k] = out[lag >= 0 ? lag : n + lag]
        }
        return result
    }
}

/// The timecode a camera stamped at the start of a file, as seconds since midnight.
nonisolated enum SourceTimecode {
    static func start(of url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .timecode).first,
            let reader = try? AVAssetReader(asset: asset)
        else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        guard reader.startReading(), let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample),
            let description = CMSampleBufferGetFormatDescription(sample),
            CMFormatDescriptionGetMediaSubType(description) == kCMTimeCodeFormatType_TimeCode32
        else { return nil }
        var frame: UInt32 = 0
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: 4, destination: &frame) == noErr else { return nil }
        let frameDuration = CMTimeCodeFormatDescriptionGetFrameDuration(description)
        guard frameDuration.isNumeric, frameDuration.seconds > 0 else { return nil }
        return Double(UInt32(bigEndian: frame)) * frameDuration.seconds
    }
}
