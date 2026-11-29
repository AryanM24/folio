import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Synchronization

/// Compiles a `Grade` into a 3D LUT on display-encoded values, cached per distinct grade, so
/// a grade costs one lookup per pixel however many controls it sets.
nonisolated enum GradeCube {
    static let size = 33
    private static let cubes = Mutex<[Grade: Data]>([:])

    static func apply(_ grade: Grade, to image: CIImage, colorSpace: CGColorSpace) -> CIImage {
        guard !grade.isNeutral else { return image }
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = image
        filter.cubeDimension = Float(size)
        filter.cubeData = cube(grade)
        filter.colorSpace = colorSpace
        return filter.outputImage ?? image
    }

    static func cube(_ grade: Grade) -> Data {
        if let hit = cubes.withLock({ $0[grade] }) { return hit }
        let curves = Curves(grade)
        let made = LogColor.makeCube(size: size) { evaluate(grade, $0, curves: curves) }
        cubes.withLock {
            if $0.count > 64 { $0.removeAll() }
            $0[grade] = made
        }
        return made
    }

    /// One display-encoded colour through the grade.
    static func evaluate(_ g: Grade, _ input: [Double], curves: Curves? = nil) -> [Double] {
        let curves = curves ?? Curves(g)
        var c = (0..<3).map { i -> Double in
            var x = input[i] + g.offset[i]
            x = g.gain[i] * (x + g.lift[i] * (1 - x))
            x = x > 0 ? pow(x, 1 / max(0.01, g.gamma[i])) : x
            return (x - g.pivot) * g.contrast + g.pivot
        }
        c = c.map { curves.master.value(clamp($0)) }
        c = [curves.red.value(clamp(c[0])), curves.green.value(clamp(c[1])), curves.blue.value(clamp(c[2]))]
        if g.saturation != 1 {
            let y = luma(c)
            c = c.map { y + ($0 - y) * g.saturation }
        }
        for s in g.secondaries { c = secondary(s, c) }
        if let hue = curves.hue { c = applyHueCurves(hue, c) }
        return c.map(clamp)
    }

    /// Hue and luminance curves: hue-based moves fade out for greys, which have no hue.
    private static func applyHueCurves(_ h: Curves.Hue, _ c: [Double]) -> [Double] {
        var (hue, sat, val) = hsv(c)
        let weight = min(1, sat * 4)
        let at = hue / 360
        if let f = h.hueVsHue { hue += (f.value(at) - 0.5) * 360 * weight }
        if let f = h.hueVsSat { sat *= 1 + (f.value(at) * 2 - 1) * weight }
        if let f = h.lumVsSat { sat *= f.value(luma(c)) * 2 }
        if let f = h.hueVsLum { val += (f.value(at) - 0.5) * weight }
        return rgb(h: hue, s: clamp(sat), v: clamp(val))
    }

    static func luma(_ c: [Double]) -> Double { 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] }

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    /// Hue, saturation and value; hue in degrees.
    static func hsv(_ c: [Double]) -> (h: Double, s: Double, v: Double) {
        let hi = c.max()!, lo = c.min()!, d = hi - lo
        guard d > 1e-9 else { return (0, 0, hi) }
        var h: Double
        if hi == c[0] {
            h = (c[1] - c[2]) / d
        } else if hi == c[1] {
            h = 2 + (c[2] - c[0]) / d
        } else {
            h = 4 + (c[0] - c[1]) / d
        }
        h = (h * 60).truncatingRemainder(dividingBy: 360)
        return (h < 0 ? h + 360 : h, hi > 0 ? d / hi : 0, hi)
    }

    static func rgb(h: Double, s: Double, v: Double) -> [Double] {
        let h6 = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let i = Int(h6) % 6, f = h6 - Double(Int(h6))
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: return [v, t, p]
        case 1: return [q, v, p]
        case 2: return [p, v, t]
        case 3: return [p, q, v]
        case 4: return [t, p, v]
        default: return [v, p, q]
        }
    }

    /// The secondary, weighted by how close the hue is to the band and how saturated the colour
    /// is, so greys and skin outside the band don't move.
    private static func secondary(_ s: HueAdjustment, _ c: [Double]) -> [Double] {
        let (h, sat, v) = hsv(c)
        var distance = abs(h - s.hue).truncatingRemainder(dividingBy: 360)
        if distance > 180 { distance = 360 - distance }
        let half = max(1, s.width / 2)
        guard distance < half, sat > 0 else { return c }
        let t = distance / half
        let weight = (1 - t * t * (3 - 2 * t)) * min(1, sat * 4)
        let shifted = rgb(h: h + s.hueShift * weight, s: min(1, sat * (1 + (s.saturation - 1) * weight)), v: v)
        return shifted.map { $0 + s.luminance * weight * 0.5 }
    }

    /// Monotone cubic curves (Fritsch–Carlson), so a curve never overshoots between points.
    struct Curves {
        let master, red, green, blue: Curve
        let hue: Hue?

        /// The four curves of `HueCurves`; `nil` where one is empty.
        struct Hue {
            let hueVsHue, hueVsSat, hueVsLum, lumVsSat: ResponseCurve?
        }

        init(_ g: Grade) {
            hue = g.hueCurves.flatMap {
                $0.isNeutral
                    ? nil
                    : Hue(
                        hueVsHue: ResponseCurve($0.hueVsHue, periodic: true), hueVsSat: ResponseCurve($0.hueVsSat, periodic: true),
                        hueVsLum: ResponseCurve($0.hueVsLum, periodic: true), lumVsSat: ResponseCurve($0.lumVsSat, periodic: false))
            }
            master = Curve(g.curve)
            red = Curve(g.redCurve)
            green = Curve(g.greenCurve)
            blue = Curve(g.blueCurve)
        }
    }

    struct Curve {
        private let xs: [Double]
        private let ys: [Double]
        private let slopes: [Double]

        init(_ points: [CurvePoint]) {
            var p = points.map { CurvePoint(x: min(1, max(0, $0.x)), y: $0.y) }.sorted { $0.x < $1.x }
            // Unpinned ends stay on the diagonal.
            if p.first.map({ $0.x > 0 }) ?? true { p.insert(CurvePoint(x: 0, y: 0), at: 0) }
            if p.last!.x < 1 { p.append(CurvePoint(x: 1, y: 1)) }
            // Drop duplicate x, keeping the later point.
            var unique: [CurvePoint] = []
            for point in p {
                if let last = unique.last, abs(last.x - point.x) < 1e-6 { unique[unique.count - 1] = point } else { unique.append(point) }
            }
            xs = unique.map(\.x)
            ys = unique.map(\.y)
            let n = xs.count
            let x: [Double] = xs, y: [Double] = ys
            var d: [Double] = []
            for i in 0..<(n - 1) {
                let dy: Double = y[i + 1] - y[i]
                let dx: Double = x[i + 1] - x[i]
                d.append(dy / dx)
            }
            var m = [Double](repeating: 0, count: n)
            m[0] = d[0]
            m[n - 1] = d[n - 2]
            for i in 1..<(n - 1) { m[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2 }
            for i in 0..<(n - 1) where d[i] != 0 {
                let a: Double = m[i] / d[i]
                let b: Double = m[i + 1] / d[i]
                let h: Double = a * a + b * b
                if h > 9 {
                    let t: Double = 3 / h.squareRoot()
                    m[i] = t * a * d[i]
                    m[i + 1] = t * b * d[i]
                }
            }
            slopes = m
        }

        func value(_ x: Double) -> Double {
            guard xs.count > 2 || ys != [0, 1] else { return x }
            let i = min(xs.count - 2, max(0, (xs.lastIndex { $0 <= x } ?? 0)))
            let h = xs[i + 1] - xs[i], t = (x - xs[i]) / h
            let t2 = t * t, t3 = t2 * t
            let h00: Double = 2 * t3 - 3 * t2 + 1
            let h10: Double = t3 - 2 * t2 + t
            let h01: Double = -2 * t3 + 3 * t2
            let h11: Double = t3 - t2
            return h00 * ys[i] + h10 * h * slopes[i] + h01 * ys[i + 1] + h11 * h * slopes[i + 1]
        }
    }
}

/// A smooth curve through points with 0.5 as "no change", for hue and luminance curves.
/// Hue curves wrap around; others hold their end values. Empty curves are `nil`.
nonisolated struct ResponseCurve {
    private let xs: [Double]
    private let ys: [Double]

    init?(_ points: [CurvePoint], periodic: Bool) {
        var p = points.filter { $0.x.isFinite && $0.y.isFinite }.map { CurvePoint(x: min(1, max(0, $0.x)), y: min(1, max(0, $0.y))) }
            .sorted { $0.x < $1.x }
        guard !p.isEmpty else { return nil }
        if periodic, p.count > 1 {
            p = p.map { CurvePoint(x: $0.x - 1, y: $0.y) } + p + p.map { CurvePoint(x: $0.x + 1, y: $0.y) }
        }
        xs = p.map(\.x)
        ys = p.map(\.y)
    }

    func value(_ x: Double) -> Double {
        guard xs.count > 1, x > xs[0] else { return ys[0] }
        guard x < xs[xs.count - 1] else { return ys[ys.count - 1] }
        let i = xs.lastIndex { $0 <= x } ?? 0
        let span = xs[i + 1] - xs[i]
        guard span > 1e-9 else { return ys[i + 1] }
        let t = (x - xs[i]) / span
        return ys[i] + (ys[i + 1] - ys[i]) * t * t * (3 - 2 * t)
    }
}
