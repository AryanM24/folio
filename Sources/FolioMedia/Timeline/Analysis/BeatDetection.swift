import Foundation

/// Onsets (drum hits, note starts) in a music track, so edits can snap to the beat.
///
/// Simple on purpose: the rise in log energy per 10 ms hop, peaks above a local adaptive
/// threshold. `grid` goes on to estimate the tempo (autocorrelation of those rises), lay a
/// regular beat grid on the best phase, and pick the downbeat (the accented one in each
/// bar). Music with a steady pulse works best; speech and ambience give a low confidence.
nonisolated enum BeatDetection {
    struct Parameters: Codable, Equatable, Sendable {
        /// How far above the local average (in standard deviations) a rise must be.
        var sensitivity = 1.5
        /// Onsets closer than this merge (100 ms ≈ 16th notes at 150 BPM).
        var minimumGap = Time(value: 1, timescale: 10)
    }

    struct Onset: Codable, Equatable, Sendable {
        /// Source time.
        var time: Time
        /// The rise in energy, for showing stronger beats bolder.
        var strength: Double
    }

    static let sampleRate = 22_050.0
    static let hop = 220  // ≈ 10 ms

    static func onsets(
        in url: URL, parameters: Parameters = Parameters(), cache: AnalysisCache? = .shared, progress: AnalysisProgress? = nil
    ) async throws -> [Onset] {
        onsets(
            energies: try await energies(in: url, cache: cache, progress: progress), hopDuration: Double(hop) / sampleRate,
            parameters: parameters)
    }

    /// Mean-square energy per hop, cached.
    static func energies(in url: URL, cache: AnalysisCache? = .shared, progress: AnalysisProgress? = nil) async throws -> [Double] {
        let compute = {
            var energies: [Double] = []
            var sum = 0.0, count = 0
            try await AudioReader.read(url, sampleRate: sampleRate, channels: 1, progress: progress) { samples in
                for s in samples {
                    sum += Double(s * s)
                    count += 1
                    if count == hop {
                        energies.append(sum / Double(hop))
                        (sum, count) = (0, 0)
                    }
                }
            }
            return energies
        }
        if let cache {
            return try await cache.value(try AnalysisCache.Key("energy", media: url, parameters: ["\(hop)"]), compute: compute)
        }
        return try await compute()
    }

    /// Tempo, beats and downbeats of `url`.
    static func grid(
        in url: URL, beatsPerBar: Int = 4, cache: AnalysisCache? = .shared, progress: AnalysisProgress? = nil
    ) async throws -> Grid? {
        grid(
            energies: try await energies(in: url, cache: cache, progress: progress), hopDuration: Double(hop) / sampleRate,
            beatsPerBar: beatsPerBar)
    }

    /// Onsets in a run of per-hop mean-square energies.
    static func onsets(energies: [Double], hopDuration: Double, parameters: Parameters) -> [Onset] {
        guard energies.count > 2 else { return [] }
        let log = energies.map { 10 * log10($0 + 1e-10) }
        let flux = [0.0] + (1..<log.count).map { max(0, log[$0] - log[$0 - 1]) }
        let window = max(1, Int(0.5 / hopDuration))  // ±0.5 s for the local statistics
        var onsets: [Onset] = []
        for i in 1..<flux.count - 1 where flux[i] > 0 && flux[i] >= flux[i - 1] && flux[i] >= flux[i + 1] {
            let lo = max(0, i - window), hi = min(flux.count, i + window + 1)
            let local = flux[lo..<hi]
            let mean = local.reduce(0, +) / Double(local.count)
            let deviation = (local.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(local.count)).squareRoot()
            // 3 dB: below that a "rise" is noise, whatever the statistics say.
            guard flux[i] > max(3, mean + parameters.sensitivity * deviation) else { continue }
            let onset = Onset(time: Time(seconds: Double(i) * hopDuration), strength: flux[i])
            if let last = onsets.last, onset.time - last.time < parameters.minimumGap {
                if onset.strength > last.strength { onsets[onsets.count - 1] = onset }
                continue
            }
            onsets.append(onset)
        }
        return onsets
    }
}

// MARK: - Tempo, beats and downbeats

nonisolated extension BeatDetection {
    struct Beat: Equatable, Sendable {
        /// Source time.
        var time: Time
        /// The rise in energy at the beat, in dB.
        var strength: Double
        /// 1 for the downbeat, up to `beatsPerBar`.
        var inBar: Int
    }

    struct Grid: Equatable, Sendable {
        var tempo: Double
        /// 0…1: how much of the pulse repeats at the tempo. Under about 0.2 there is no steady beat.
        var confidence: Double
        var beatsPerBar: Int
        var beats: [Beat]
        var downbeats: [Time] { beats.filter { $0.inBar == 1 }.map(\.time) }
    }

    /// Energy rises per hop: the signal both the tempo and the beat positions come from.
    static func flux(energies: [Double]) -> [Double] {
        let log = energies.map { 10 * log10($0 + 1e-10) }
        guard log.count > 1 else { return [] }
        return [0.0] + (1..<log.count).map { max(0, log[$0] - log[$0 - 1]) }
    }

    /// The tempo (60 to 200 BPM, leaning to 120 where octaves tie), the beat positions on
    /// the phase that collects the most energy, and the downbeat among `beatsPerBar` beats.
    /// `nil` when the track is too short or has no onsets at all.
    static func grid(energies: [Double], hopDuration: Double, beatsPerBar: Int = 4) -> Grid? {
        let flux = flux(energies: energies)
        let bpb = max(2, min(12, beatsPerBar))
        let minLag = Int((60 / 200 / hopDuration).rounded(.down)), maxLag = Int((60 / 60 / hopDuration).rounded(.up))
        guard flux.count > maxLag * 3, flux.contains(where: { $0 > 0 }) else { return nil }
        let mean = flux.reduce(0, +) / Double(flux.count)
        let centred = flux.map { $0 - mean }
        let zero = centred.reduce(0) { $0 + $1 * $1 }
        guard zero > 0 else { return nil }

        // Autocorrelation over the tempo range, weighted toward 120 BPM so half and double time don't tie.
        var acf = [Double](repeating: 0, count: maxLag + 2)
        for lag in max(1, minLag - 1)...maxLag + 1 {
            var sum = 0.0
            for i in lag..<centred.count { sum += centred[i] * centred[i - lag] }
            acf[lag] = sum / zero * Double(centred.count) / Double(centred.count - lag)
        }
        func weighted(_ lag: Int) -> Double {
            let bpm = 60 / (Double(lag) * hopDuration)
            let octaves = log2(bpm / 120)
            return acf[lag] * exp(-octaves * octaves / 2)
        }
        guard let best = (minLag...maxLag).max(by: { weighted($0) < weighted($1) }), acf[best] > 0 else { return nil }
        // Parabolic interpolation: the period is rarely a whole number of hops.
        var period = Double(best)
        let (a, b, c) = (acf[best - 1], acf[best], acf[best + 1])
        if a < b, c < b, a - 2 * b + c < 0 { period += 0.5 * (a - c) / (a - 2 * b + c) }
        let tempo = 60 / (period * hopDuration)

        // Phase: where a grid of this period lands on the most energy (±2 hops of slack).
        func peak(_ centre: Int, _ radius: Int) -> Double {
            let lo = max(0, centre - radius), hi = min(flux.count - 1, centre + radius)
            return lo > hi ? 0 : flux[lo...hi].max() ?? 0
        }
        var bestPhase = 0, bestScore = -1.0
        for phase in 0..<Int(period.rounded(.up)) {
            var score = 0.0
            var k = 0
            while Int((Double(phase) + Double(k) * period).rounded()) < flux.count {
                score += peak(Int((Double(phase) + Double(k) * period).rounded()), 2)
                k += 1
            }
            if score > bestScore { (bestPhase, bestScore) = (phase, score) }
        }

        var beats: [Beat] = []
        var k = 0
        while true {
            let at = Int((Double(bestPhase) + Double(k) * period).rounded())
            guard at < flux.count else { break }
            beats.append(Beat(time: Time(seconds: Double(at) * hopDuration), strength: peak(at, 3), inBar: 1))
            k += 1
        }
        // Silence before and after the music isn't on the beat.
        while let first = beats.first, first.strength < 1 { beats.removeFirst() }
        while let last = beats.last, last.strength < 1 { beats.removeLast() }
        guard !beats.isEmpty else { return nil }

        // The downbeat is the position in the bar that carries the most energy on average.
        var totals = [Double](repeating: 0, count: bpb), counts = [Int](repeating: 0, count: bpb)
        for (i, beat) in beats.enumerated() {
            totals[i % bpb] += beat.strength
            counts[i % bpb] += 1
        }
        let averages = (0..<bpb).map { counts[$0] > 0 ? totals[$0] / Double(counts[$0]) : 0 }
        let down = averages.indices.max { averages[$0] < averages[$1] } ?? 0
        for i in beats.indices { beats[i].inBar = (i - down + bpb * (beats.count + 1)) % bpb + 1 }
        return Grid(tempo: tempo, confidence: min(1, max(0, acf[best])), beatsPerBar: bpb, beats: beats)
    }
}
