import Foundation

/// Finds the correction that makes one frame look like another: per channel, on the
/// display-encoded picture (close to how the eye weighs it).
nonisolated enum ColorMatch {
    enum Method: String, CaseIterable, Sendable {
        /// Shift and scale each channel so its mean and spread match (gain + offset; gentle).
        case stats
        /// Reshape each channel's histogram into the reference's (exact, can be strong).
        case histogram
    }

    /// Per-channel mean and standard deviation, 0…1.
    static func moments(_ histogram: [Int]) -> (mean: Double, std: Double) {
        let total = Double(histogram.reduce(0, +))
        guard total > 0 else { return (0.5, 0.2) }
        let mean = ColorScopes.mean(histogram) / 255
        let variance = histogram.enumerated().reduce(0.0) { $0 + Double($1.element) * pow(Double($1.offset) / 255 - mean, 2) } / total
        return (mean, variance.squareRoot())
    }

    /// `target`'s grade settings that pull it toward `reference`; `strength` 0…1 is how far.
    /// Only offset and gain (`stats`) or the red, green and blue curves (`histogram`) are set.
    static func correction(
        target: ColorScopes, reference: ColorScopes, method: Method = .stats, strength: Double = 1, into base: Grade = Grade()
    ) -> Grade {
        let s = min(1, max(0, strength))
        var grade = base
        switch method {
        case .stats:
            var gain = [1.0, 1.0, 1.0], offset = [0.0, 0.0, 0.0]
            for c in 0..<3 {
                let t = moments(target.histogram[c]), r = moments(reference.histogram[c])
                // A flat target has no spread to scale: shift only.
                let a = t.std > 0.01 ? min(2, max(0.5, r.std / t.std)) : 1
                let blended = 1 + (a - 1) * s
                gain[c] = blended
                // y = a·x + (mr − a·mt) = gain · (x + offset)
                offset[c] = ((r.mean - a * t.mean) * s) / blended
            }
            grade.gain = ColorTriple(gain[0], gain[1], gain[2])
            grade.offset = ColorTriple(offset[0], offset[1], offset[2])
        case .histogram:
            let curves = (0..<3).map { c in curve(from: target.histogram[c], to: reference.histogram[c], strength: s) }
            grade.redCurve = curves[0]
            grade.greenCurve = curves[1]
            grade.blueCurve = curves[2]
        }
        return grade
    }

    /// The mapping that sends `source`'s cumulative histogram onto `reference`'s, as 17 points.
    static func curve(from source: [Int], to reference: [Int], strength: Double) -> [CurvePoint] {
        func cdf(_ h: [Int]) -> [Double] {
            let total = Double(max(1, h.reduce(0, +)))
            var running = 0.0
            return h.map {
                running += Double($0)
                return running / total
            }
        }
        let a = cdf(source), b = cdf(reference)
        var points: [CurvePoint] = []
        var last = 0.0
        for i in 0...16 {
            let x = Double(i) / 16
            let level = min(255, Int((x * 255).rounded()))
            let target = a[level]
            let matched = Double(b.firstIndex { $0 >= target - 1e-9 } ?? 255) / 255
            let y = max(last, x + (matched - x) * strength)
            last = y
            points.append(CurvePoint(x: x, y: min(1, y)))
        }
        return points
    }
}
