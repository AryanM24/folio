import CoreGraphics
import Foundation
import ImageIO

/// What a colourist reads off a frame: histograms (red, green, blue, luma), a waveform and
/// a vectorscope, computed on the display-encoded picture (sRGB bytes). `summary` turns them
/// into numbers for agents; `image` draws them for people and for the `inspect_color` tool.
nonisolated struct ColorScopes: Sendable {
    static let waveformColumns = 128
    static let waveformRows = 64
    static let vectorSize = 96

    /// Red, green, blue and luma counts per 8-bit level.
    var histogram: [[Int]]
    /// Luma counts, `waveformColumns` × `waveformRows`, row 0 = black.
    var waveform: [Int]
    /// Chroma counts on a `vectorSize` square: x is Cb, y is Cr, centre is grey.
    var vector: [Int]
    var pixelCount: Int

    /// An RGBA8 picture of at most `maxDimension` on its long side, sRGB.
    static func pixels(of image: CGImage, maxDimension: Int = 480) -> (bytes: [UInt8], width: Int, height: Int)? {
        let scale = min(1, Double(maxDimension) / Double(max(image.width, image.height, 1)))
        let w = max(1, Int((Double(image.width) * scale).rounded())), h = max(1, Int((Double(image.height) * scale).rounded()))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard
                let context = CGContext(
                    data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? (bytes, w, h) : nil
    }

    init(rgba: [UInt8], width: Int, height: Int) {
        histogram = Array(repeating: Array(repeating: 0, count: 256), count: 4)
        waveform = Array(repeating: 0, count: Self.waveformColumns * Self.waveformRows)
        vector = Array(repeating: 0, count: Self.vectorSize * Self.vectorSize)
        pixelCount = width * height
        guard width > 0, height > 0, rgba.count >= width * height * 4 else {
            pixelCount = 0
            return
        }
        let half = Double(Self.vectorSize) / 2
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let r = Double(rgba[i]), g = Double(rgba[i + 1]), b = Double(rgba[i + 2])
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                histogram[0][Int(r)] += 1
                histogram[1][Int(g)] += 1
                histogram[2][Int(b)] += 1
                histogram[3][min(255, Int(luma.rounded()))] += 1
                let column = min(Self.waveformColumns - 1, x * Self.waveformColumns / width)
                let row = min(Self.waveformRows - 1, Int(luma / 256 * Double(Self.waveformRows)))
                waveform[row * Self.waveformColumns + column] += 1
                // BT.709 chroma, −0.5…0.5 each.
                let cb = (b - luma) / 1.8556 / 255, cr = (r - luma) / 1.5748 / 255
                let vx = min(Self.vectorSize - 1, max(0, Int((cb * 2 * half + half).rounded(.down))))
                let vy = min(Self.vectorSize - 1, max(0, Int((cr * 2 * half + half).rounded(.down))))
                vector[vy * Self.vectorSize + vx] += 1
            }
        }
    }

    init(_ image: CGImage, maxDimension: Int = 480) {
        if let p = Self.pixels(of: image, maxDimension: maxDimension) {
            self.init(rgba: p.bytes, width: p.width, height: p.height)
        } else {
            self.init(rgba: [], width: 0, height: 0)
        }
    }

    // MARK: Numbers

    /// The level (0…255) below which `fraction` of the pixels fall.
    static func percentile(_ counts: [Int], _ fraction: Double) -> Int {
        let total = counts.reduce(0, +)
        guard total > 0 else { return 0 }
        let target = Double(total) * fraction
        var running = 0.0
        for (level, n) in counts.enumerated() {
            running += Double(n)
            if running >= target { return level }
        }
        return 255
    }

    static func mean(_ counts: [Int]) -> Double {
        let total = counts.reduce(0, +)
        guard total > 0 else { return 0 }
        return counts.enumerated().reduce(0.0) { $0 + Double($1.offset * $1.element) } / Double(total)
    }

    /// Numbers an agent can read: per-channel levels, 16-bin histograms (percent of pixels),
    /// the waveform in 8 vertical bands, and the vectorscope's hue and saturation picture.
    func summary() -> [String: Any] {
        func r2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
        let names = ["red", "green", "blue", "luma"]
        var channels: [String: Any] = [:]
        for (n, name) in names.enumerated() {
            let h = histogram[n]
            let total = Double(max(1, pixelCount))
            channels[name] =
                [
                    "mean": r2(Self.mean(h) / 255), "min": Double(h.firstIndex { $0 > 0 } ?? 0) / 255,
                    "max": Double(h.lastIndex { $0 > 0 } ?? 0) / 255, "p1": r2(Double(Self.percentile(h, 0.01)) / 255),
                    "p50": r2(Double(Self.percentile(h, 0.5)) / 255), "p99": r2(Double(Self.percentile(h, 0.99)) / 255),
                    "clipped_black_pct": r2(Double(h[0]) / total * 100), "clipped_white_pct": r2(Double(h[255]) / total * 100),
                    "bins_pct": (0..<16).map { b in r2(Double(h[(b * 16)..<(b * 16 + 16)].reduce(0, +)) / total * 100) },
                ] as [String: Any]
        }
        // Waveform: per band of columns, where the middle 90 % of luma sits.
        let bands = 8, per = Self.waveformColumns / bands
        var wave: [[String: Any]] = []
        for band in 0..<bands {
            var rows = Array(repeating: 0, count: Self.waveformRows)
            for row in 0..<Self.waveformRows {
                for c in (band * per)..<((band + 1) * per) { rows[row] += waveform[row * Self.waveformColumns + c] }
            }
            let scale = Double(Self.waveformRows)
            wave.append([
                "band": band, "p5": r2(Double(Self.percentile(rows, 0.05)) / scale), "p50": r2(Double(Self.percentile(rows, 0.5)) / scale),
                "p95": r2(Double(Self.percentile(rows, 0.95)) / scale),
            ])
        }
        return [
            "pixels": pixelCount, "channels": channels, "waveform": wave, "vectorscope": vectorSummary(),
            "contrast": r2(Double(Self.percentile(histogram[3], 0.95) - Self.percentile(histogram[3], 0.05)) / 255),
        ]
    }

    /// Hue sectors and the average chroma: colourists read "a push toward orange" off these.
    private func vectorSummary() -> [String: Any] {
        func r2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
        let n = Self.vectorSize, half = Double(n) / 2
        var sectors = Array(repeating: 0.0, count: 12)
        var sumCb = 0.0, sumCr = 0.0, sumChroma = 0.0, weight = 0.0, skin = 0.0, saturated = 0.0
        for y in 0..<n {
            for x in 0..<n {
                let count = Double(vector[y * n + x])
                guard count > 0 else { continue }
                let cb = (Double(x) + 0.5 - half) / (2 * half), cr = (Double(y) + 0.5 - half) / (2 * half)
                let chroma = (cb * cb + cr * cr).squareRoot()
                sumCb += cb * count
                sumCr += cr * count
                weight += count
                guard chroma > 0.03 else { continue }
                sumChroma += chroma * count
                saturated += count
                // Degrees around the scope like a vectorscope: red near 103°, counter-clockwise from +Cb.
                let angle = (atan2(cr, cb) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
                sectors[min(11, Int(angle / 30))] += count
                if abs(angle - 123) < 12 { skin += count }
            }
        }
        let total = max(1, weight)
        let castAngle = (atan2(sumCr, sumCb) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        let sectorTotal = max(1, sectors.reduce(0, +))
        return [
            "mean_chroma": r2(sumChroma / max(1, saturated)), "saturated_pct": r2(saturated / total * 100),
            "cast_strength": r2(hypot(sumCb, sumCr) / total), "cast_angle_deg": r2(castAngle),
            "skin_tone_line_pct": r2(skin / max(1, saturated) * 100),
            "hue_sectors_pct": sectors.map { r2($0 / sectorTotal * 100) },
            "note":
                "Angles run counter-clockwise from +Cb (blue); red is near 103, yellow near 167, green near 241, cyan near 283, blue near 347 and magenta near 61. Sectors are 30 degrees wide starting at 0.",
        ]
    }

    // MARK: Picture

    /// The scopes side by side: RGB histogram, luma waveform and vectorscope.
    func image(size: CGSize = CGSize(width: 960, height: 320)) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        guard
            let context = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(gray: 0.06, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let pad = 8.0, panel = (Double(w) - pad * 4) / 3
        let area = { (i: Int) in CGRect(x: pad + Double(i) * (panel + pad), y: pad, width: panel, height: Double(h) - pad * 2) }
        drawHistogram(context, area(0))
        drawWaveform(context, area(1))
        drawVector(context, area(2))
        return context.makeImage()
    }

    private func grid(_ c: CGContext, _ r: CGRect, lines: Int) {
        c.setStrokeColor(gray: 0.3, alpha: 1)
        c.setLineWidth(0.5)
        for i in 0...lines {
            let y = r.minY + r.height * Double(i) / Double(lines)
            c.move(to: CGPoint(x: r.minX, y: y))
            c.addLine(to: CGPoint(x: r.maxX, y: y))
        }
        c.strokePath()
    }

    private func drawHistogram(_ c: CGContext, _ r: CGRect) {
        grid(c, r, lines: 4)
        let peak = Double(max(1, histogram.prefix(4).flatMap { $0 }.max() ?? 1))
        let colors: [(CGFloat, CGFloat, CGFloat)] = [(1, 0.25, 0.25), (0.25, 1, 0.25), (0.35, 0.5, 1), (1, 1, 1)]
        for channel in [3, 0, 1, 2] {
            let (cr, cg, cb) = colors[channel]
            c.setStrokeColor(red: cr, green: cg, blue: cb, alpha: channel == 3 ? 0.9 : 0.7)
            c.setLineWidth(1)
            for level in 0..<256 {
                let x = r.minX + r.width * Double(level) / 255
                // Square root keeps small populations visible next to a big peak.
                let height = (Double(histogram[channel][level]) / peak).squareRoot() * r.height
                c.move(to: CGPoint(x: x, y: r.minY))
                c.addLine(to: CGPoint(x: x, y: r.minY + height))
            }
            c.strokePath()
        }
    }

    private func drawWaveform(_ c: CGContext, _ r: CGRect) {
        let peak = Double(max(1, waveform.max() ?? 1))
        let cw = r.width / Double(Self.waveformColumns), rh = r.height / Double(Self.waveformRows)
        for row in 0..<Self.waveformRows {
            for column in 0..<Self.waveformColumns {
                let n = Double(waveform[row * Self.waveformColumns + column])
                guard n > 0 else { continue }
                let a = min(1, 0.15 + (n / peak).squareRoot())
                c.setFillColor(red: 0.4, green: 1, blue: 0.5, alpha: a)
                c.fill(CGRect(x: r.minX + Double(column) * cw, y: r.minY + Double(row) * rh, width: cw + 0.5, height: rh + 0.5))
            }
        }
        grid(c, r, lines: 4)
    }

    private func drawVector(_ c: CGContext, _ r: CGRect) {
        let side = min(r.width, r.height)
        let box = CGRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side)
        c.setStrokeColor(gray: 0.3, alpha: 1)
        c.setLineWidth(0.5)
        c.strokeEllipse(in: box)
        c.strokeEllipse(in: box.insetBy(dx: side / 4, dy: side / 4))
        c.move(to: CGPoint(x: box.minX, y: box.midY))
        c.addLine(to: CGPoint(x: box.maxX, y: box.midY))
        c.move(to: CGPoint(x: box.midX, y: box.minY))
        c.addLine(to: CGPoint(x: box.midX, y: box.maxY))
        c.strokePath()
        let n = Self.vectorSize, peak = Double(max(1, vector.max() ?? 1)), cell = side / Double(n)
        for y in 0..<n {
            for x in 0..<n {
                let count = Double(vector[y * n + x])
                guard count > 0 else { continue }
                // The cell's own colour at mid brightness, so hue reads off the scope.
                let cb = (Double(x) + 0.5 - Double(n) / 2) / Double(n), cr = (Double(y) + 0.5 - Double(n) / 2) / Double(n)
                let luma = 0.6
                let red = min(1, max(0, luma + 1.5748 * cr)), blue = min(1, max(0, luma + 1.8556 * cb))
                let green = min(1, max(0, (luma - 0.2126 * red - 0.0722 * blue) / 0.7152))
                c.setFillColor(red: red, green: green, blue: blue, alpha: min(1, 0.25 + (count / peak).squareRoot()))
                c.fill(CGRect(x: box.minX + Double(x) * cell, y: box.minY + Double(y) * cell, width: cell + 0.5, height: cell + 0.5))
            }
        }
    }

    /// The scope picture as PNG.
    func png(size: CGSize = CGSize(width: 960, height: 320)) -> Data? {
        guard let image = image(size: size) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
