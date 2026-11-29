import AVFoundation
import AppKit
import CoreImage
import FolioKit
import ImageIO
import Testing

@testable import FolioMedia

// Colour, scopes, stylised effects, masks, text and captions: the maths on pixels, then the
// ops on a project file.

private let allowAll: VideoAgent.PathCheck = { path, _ in URL(filePath: path) }

private func json(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
private func object(_ data: Data) throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]) }

@discardableResult
private func edit(_ project: URL, _ ops: [[String: Any]]) async throws -> [String: Any] {
    try object(try await VideoAgent.edit(project, ops: try json(ops), dryRun: false, check: allowAll))
}

private func makeProject(level: UInt8? = nil, seconds: Double = 2) async throws -> (folder: URL, project: URL, video: URL) {
    let folder = try TestMedia.folder()
    let video = try await TestMedia.video(in: folder, seconds: seconds, width: 320, height: 180, level: level)
    let project = folder.appending(path: "cut.folio-video")
    _ = try await VideoAgent.create(project, sources: [video], request: Data())
    return (folder, project, video)
}

private let ci = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])

/// RGBA of one pixel (x, y from the top-left), 0…1, sRGB.
private func pixel(_ image: CIImage, _ x: Int, _ y: Int) -> [Double] {
    var bytes = [UInt8](repeating: 0, count: 4)
    let rect = CGRect(x: image.extent.minX + Double(x), y: image.extent.maxY - Double(y) - 1, width: 1, height: 1)
    CIContext().render(
        image, toBitmap: &bytes, rowBytes: 4, bounds: rect, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    return bytes.map { Double($0) / 255 }
}

private func solid(_ r: Double, _ g: Double, _ b: Double, size: Int = 64) -> CIImage {
    CIImage(color: CIColor(red: r, green: g, blue: b, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!).cropped(
        to: CGRect(x: 0, y: 0, width: size, height: size))
}

private func context(_ masks: [ClipMask] = [], offset: Time = .zero) -> EffectGraph.Context {
    let scene = RenderScene(canvas: CanvasSize(width: 64, height: 64), background: .black, colorSpace: .rec709)
    return EffectGraph.Context(offset: offset, time: offset, sourceTime: nil, source: nil, scene: scene, masks: masks)
}

@Suite("Hue curves")
struct HueCurveTests {
    @Test("A grade without hue curves, or with empty ones, changes nothing")
    func neutral() {
        var g = Grade()
        g.hueCurves = HueCurves()
        #expect(g.hueCurves?.isNeutral == true)
        for c in [[0.9, 0.2, 0.1], [0.3, 0.6, 0.3]] {
            #expect(zip(GradeCube.evaluate(g, c), c).allSatisfy { abs($0 - $1) < 1e-9 })
        }
    }

    @Test("Hue vs hue turns a hue; greys stay put")
    func hueVsHue() {
        var g = Grade()
        // Red (0°) pushed a third of the way round: +120° makes green.
        g.hueCurves = HueCurves(hueVsHue: [CurvePoint(x: 0, y: 0.5 + 120.0 / 360)])
        let green = GradeCube.evaluate(g, [0.8, 0.1, 0.1])
        #expect(green[1] > green[0] && green[1] > green[2])
        let grey = GradeCube.evaluate(g, [0.5, 0.5, 0.5])
        #expect(zip(grey, [0.5, 0.5, 0.5]).allSatisfy { abs($0 - $1) < 1e-6 })
    }

    @Test("Hue vs saturation removes it from one hue only; hue vs luminance lifts")
    func hueVsSatAndLum() {
        var g = Grade()
        g.hueCurves = HueCurves(hueVsSat: [
            CurvePoint(x: 0, y: 0), CurvePoint(x: 0.25, y: 0.5), CurvePoint(x: 0.5, y: 0.5), CurvePoint(x: 0.75, y: 0.5),
        ])
        let red = GradeCube.evaluate(g, [0.8, 0.2, 0.2])
        #expect(red.max()! - red.min()! < 0.1)  // nearly grey now
        let blue = GradeCube.evaluate(g, [0.2, 0.3, 0.8])
        #expect(abs(blue[2] - 0.8) < 0.02)
        var l = Grade()
        l.hueCurves = HueCurves(hueVsLum: [CurvePoint(x: 0, y: 0.8)])
        #expect(GradeCube.evaluate(l, [0.5, 0.2, 0.2])[0] > 0.5)
    }

    @Test("Luminance vs saturation works on brightness, and hue curves wrap around")
    func lumVsSat() {
        var g = Grade()
        g.hueCurves = HueCurves(lumVsSat: [CurvePoint(x: 0, y: 0.5), CurvePoint(x: 0.5, y: 0.5), CurvePoint(x: 1, y: 0)])
        let bright = GradeCube.evaluate(g, [1, 0.9, 0.9])
        #expect(bright.max()! - bright.min()! < 0.06)
        let mid = GradeCube.evaluate(g, [0.5, 0.3, 0.3])
        #expect(mid[0] - mid[1] > 0.15)
        let curve = ResponseCurve([CurvePoint(x: 0.95, y: 1), CurvePoint(x: 0.05, y: 0)], periodic: true)!
        #expect(abs(curve.value(0.0) - 0.5) < 0.05)  // halfway between across the seam
        #expect(ResponseCurve([], periodic: true) == nil)
    }

    @Test("A grade with hue curves still decodes from a file without them")
    func compatibility() throws {
        let old = try JSONEncoder().encode(Grade())
        var dictionary = try object(old)
        dictionary["hueCurves"] = nil
        let decoded = try JSONDecoder().decode(Grade.self, from: try json(dictionary))
        #expect(decoded.hueCurves == nil)
        var g = Grade()
        g.hueCurves = HueCurves(hueVsSat: [CurvePoint(x: 0.1, y: 0.9)])
        #expect(try JSONDecoder().decode(Grade.self, from: JSONEncoder().encode(g)) == g)
    }
}

@Suite("Scopes and colour matching")
struct ScopeTests {
    private func frame(_ r: UInt8, _ g: UInt8, _ b: UInt8, width: Int = 32, height: Int = 16) -> ColorScopes {
        var bytes = [UInt8]()
        for _ in 0..<(width * height) { bytes += [r, g, b, 255] }
        return ColorScopes(rgba: bytes, width: width, height: height)
    }

    @Test("A flat orange frame reads as orange on every scope")
    func flat() throws {
        let s = frame(230, 120, 40)
        #expect(s.pixelCount == 512)
        let summary = s.summary()
        let channels = try #require(summary["channels"] as? [String: Any])
        let red = try #require(channels["red"] as? [String: Any])
        #expect(abs((red["mean"] as? Double ?? 0) - 230.0 / 255) < 0.01)
        #expect(red["clipped_white_pct"] as? Double == 0)
        let vector = try #require(summary["vectorscope"] as? [String: Any])
        #expect((vector["cast_strength"] as? Double ?? 0) > 0.1)
        let sectors = try #require(vector["hue_sectors_pct"] as? [Double])
        #expect(sectors.max() == 100)
        #expect(ColorScopes.percentile(s.histogram[0], 0.5) == 230)
    }

    @Test("Clipping and the waveform follow brightness; the picture draws")
    func clipping() throws {
        let s = frame(255, 255, 255)
        let luma = try #require((s.summary()["channels"] as? [String: Any])?["luma"] as? [String: Any])
        #expect(luma["clipped_white_pct"] as? Double == 100)
        #expect(s.waveform.suffix(ColorScopes.waveformColumns).reduce(0, +) == 512)  // top row only
        let png = try #require(s.png())
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test("Stats matching moves a dark flat-ish frame to the reference's mean")
    func statsMatch() {
        let target = frame(60, 60, 60), reference = frame(200, 150, 100)
        let grade = ColorMatch.correction(target: target, reference: reference)
        let out = GradeCube.evaluate(grade, [60.0 / 255, 60.0 / 255, 60.0 / 255])
        #expect(abs(out[0] - 200.0 / 255) < 0.02 && abs(out[1] - 150.0 / 255) < 0.02 && abs(out[2] - 100.0 / 255) < 0.02)
        let half = ColorMatch.correction(target: target, reference: reference, strength: 0.5)
        #expect(GradeCube.evaluate(half, [60.0 / 255, 60.0 / 255, 60.0 / 255])[0] < out[0])
        #expect(ColorMatch.correction(target: target, reference: reference, strength: 0) == Grade())
    }

    @Test("Histogram matching builds monotone curves")
    func histogramMatch() {
        var a = [Int](repeating: 0, count: 256), b = a
        for i in 0..<256 {
            a[i] = i < 128 ? 10 : 0
            b[i] = i >= 100 ? 5 : 0
        }
        let curve = ColorMatch.curve(from: a, to: b, strength: 1)
        #expect(curve.count == 17)
        #expect(zip(curve, curve.dropFirst()).allSatisfy { $0.y <= $1.y })
        #expect(curve.last!.y > 0.9 && curve.first!.y >= 0.35)
    }
}

@Suite("Stylised effects")
struct StyleEffectTests {
    private func apply(_ s: StyleEffect, _ image: CIImage) -> CIImage { EffectGraph.stylize(s, image, context()).cropped(to: image.extent) }

    @Test("Invert, posterize and black and white")
    func simple() {
        let inverted = apply(StyleEffect(.invert), solid(0.2, 0.2, 0.2))
        #expect(abs(pixel(inverted, 5, 5)[0] - 0.8) < 0.03)
        let poster = apply(StyleEffect(.posterize, amount: 1), solid(0.45, 0.45, 0.45))
        let level = pixel(poster, 5, 5)[0]
        #expect(level < 0.2 || level > 0.8)  // two levels
        let red = solid(0.9, 0.1, 0.1)
        let plain = pixel(apply(StyleEffect(.blackAndWhite), red), 5, 5)
        #expect(abs(plain[0] - plain[1]) < 0.02)
        let filtered = pixel(apply(StyleEffect(.blackAndWhite, option: "red"), red), 5, 5)
        #expect(filtered[0] > plain[0] + 0.15)  // a red filter lightens red
    }

    @Test("Luma key clears darks, or brights")
    func lumaKey() {
        let dark = EffectGraph.lumaKey(solid(0.02, 0.02, 0.02), cutoff: 0.2, softness: 0.05, keepBright: true)
        #expect(pixel(dark, 3, 3)[3] < 0.05)
        let bright = EffectGraph.lumaKey(solid(0.9, 0.9, 0.9), cutoff: 0.2, softness: 0.05, keepBright: true)
        #expect(pixel(bright, 3, 3)[3] > 0.95)
        let keepDark = EffectGraph.lumaKey(solid(0.9, 0.9, 0.9), cutoff: 0.8, softness: 0.05, keepBright: false)
        #expect(pixel(keepDark, 3, 3)[3] < 0.05)
    }

    @Test("Mirror copies one half onto the other; chromatic aberration splits an edge")
    func geometry() {
        let left = solid(1, 0, 0, size: 128).cropped(to: CGRect(x: 0, y: 0, width: 128, height: 200))
        let right = solid(0, 0, 1, size: 128).transformed(by: CGAffineTransform(translationX: 128, y: 0))
        let split = right.composited(over: left).cropped(to: CGRect(x: 0, y: 0, width: 256, height: 200))
        let mirrored = apply(StyleEffect(.mirror, option: "horizontal"), split)
        #expect(pixel(mirrored, 200, 10)[0] > 0.9 && pixel(mirrored, 200, 10)[2] < 0.1)
        let fringed = apply(StyleEffect(.chromaticAberration, amount: 1), split)
        let seam = pixel(fringed, 129, 10)
        #expect(seam[0] > 0.05 && seam[2] > 0.05 && seam != pixel(split, 129, 10))
    }

    @Test("Glow, pixelate, halftone, VHS, edges and noise reduction keep the frame's size")
    func rest() {
        let input = solid(0.5, 0.4, 0.3, size: 96)
        for kind in [StyleEffect.Kind.glow, .pixelate, .halftone, .vhs, .edge, .noiseReduction] {
            let out = EffectGraph.stylize(StyleEffect(kind), input, context())
            #expect(!out.extent.isEmpty, "\(kind)")
            #expect(pixel(out.cropped(to: input.extent), 10, 10)[3] > 0.99)
        }
    }

    @Test("Effect values survive a save and the upsert key is the effect's name")
    func codableAndKeys() throws {
        let kind = EffectKind.stylize(StyleEffect(.lumaKey, option: "bright"))
        #expect(try JSONDecoder().decode(EffectKind.self, from: JSONEncoder().encode(kind)) == kind)
        #expect(VideoOps.key(of: kind) == "luma_key")
        #expect(VideoOps.key(of: .stylize(StyleEffect(.chromaticAberration))) == "chromatic_aberration")
    }
}

@Suite("Masks")
struct MaskTests {
    private func matte(_ mask: ClipMask) -> CIImage {
        MaskRender.matte([mask], in: CGRect(x: 0, y: 0, width: 100, height: 100), context([mask]))
    }

    @Test("Rectangles, ellipses, rounded rectangles and polygons cover their shape")
    func shapes() {
        var m = ClipMask()
        m.rect.setConstant(Rect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        #expect(pixel(matte(m), 50, 50)[0] > 0.99 && pixel(matte(m), 10, 10)[0] < 0.01)
        m.kind = .ellipse
        #expect(pixel(matte(m), 50, 50)[0] > 0.99 && pixel(matte(m), 27, 27)[0] < 0.05)  // a corner of the box is outside the circle
        m.kind = .roundedRect
        m.cornerRadius = 0.5
        #expect(pixel(matte(m), 50, 50)[0] > 0.99 && pixel(matte(m), 27, 27)[0] < 0.05)
        m.kind = .polygon
        m.rect.setConstant(Rect(x: 0, y: 0, width: 1, height: 1))
        m.points = [Vec2(x: 0.1, y: 0.1), Vec2(x: 0.9, y: 0.1), Vec2(x: 0.5, y: 0.9)]
        #expect(pixel(matte(m), 50, 30)[0] > 0.95 && pixel(matte(m), 10, 90)[0] < 0.05)
        m.smooth = true
        #expect(pixel(matte(m), 50, 40)[0] > 0.9)
    }

    @Test("Invert, opacity and feather")
    func modifiers() {
        var m = ClipMask()
        m.rect.setConstant(Rect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        m.invert = true
        #expect(pixel(matte(m), 50, 50)[0] < 0.01 && pixel(matte(m), 5, 5)[0] > 0.99)
        m.invert = false
        m.opacity.setConstant(0.5)
        #expect(abs(pixel(matte(m), 50, 50)[0] - 0.735) < 0.03)  // half weight in the linear working space, read as sRGB
        m.opacity.setConstant(1)
        m.feather.setConstant(0.05)
        let edge = pixel(matte(m), 25, 50)[0]
        #expect(edge > 0.2 && edge < 0.8)
    }

    @Test("A shape follows its keyframes")
    func animated() {
        var m = ClipMask()
        m.rect.set(Rect(x: 0, y: 0.4, width: 0.2, height: 0.2), at: .zero)
        m.rect.set(Rect(x: 0.8, y: 0.4, width: 0.2, height: 0.2), at: Time(seconds: 2))
        let at = { (s: Double) in
            MaskRender.matte([m], in: CGRect(x: 0, y: 0, width: 100, height: 100), context([m], offset: Time(seconds: s)))
        }
        #expect(pixel(at(0), 10, 50)[0] > 0.99 && pixel(at(0), 90, 50)[0] < 0.01)
        #expect(pixel(at(2), 90, 50)[0] > 0.99 && pixel(at(2), 10, 50)[0] < 0.01)
    }

    @Test("A person mask with no analysis yet shows everything")
    func pendingPerson() {
        var m = ClipMask()
        m.kind = .person
        #expect(pixel(matte(m), 50, 50)[0] > 0.99 && pixel(matte(m), 1, 1)[0] > 0.99)
    }

    @Test("An effect limited to a mask changes only the inside")
    func limitedEffect() {
        var mask = ClipMask()
        mask.target = .effects
        mask.rect.setConstant(Rect(x: 0, y: 0, width: 0.5, height: 1))
        var invert = Effect(.stylize(StyleEffect(.invert)))
        invert.maskIDs = [mask.id]
        let out = EffectGraph.apply([invert], to: solid(0.2, 0.2, 0.2, size: 100), context([mask]))
        #expect(abs(pixel(out, 10, 50)[0] - 0.8) < 0.03)
        #expect(abs(pixel(out, 90, 50)[0] - 0.2) < 0.03)
    }

    @Test("Mask keyframes are rebased with the clip, and masks persist in the file")
    func modelRoundTrip() throws {
        var clip = Clip(content: .color(.white), duration: Time(seconds: 4))
        var mask = ClipMask()
        mask.rect.set(Rect(x: 0, y: 0, width: 0.2, height: 0.2), at: .zero)
        mask.rect.set(Rect(x: 0.8, y: 0, width: 0.2, height: 0.2), at: Time(seconds: 4))
        clip.masks = [mask]
        let tail = clip.reframed(to: TimeRange(start: Time(seconds: 2), end: Time(seconds: 4)))
        #expect(abs(tail.masks![0].rect.value(at: .zero).x - 0.4) < 1e-6)
        #expect(try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(clip)) == clip)
        // A clip from before masks existed.
        var dictionary = try object(try JSONEncoder().encode(Clip(content: .color(.white), duration: Time(seconds: 1))))
        dictionary["masks"] = nil
        #expect(try JSONDecoder().decode(Clip.self, from: try json(dictionary)).masks == nil)
    }
}

@Suite("Tracking")
struct TrackingTests {
    @Test("Tracker samples become clip-relative keyframes")
    func keyframes() throws {
        let clip = Clip(
            content: .media(source: SourceID()), start: Time(seconds: 10), duration: Time(seconds: 4), sourceStart: Time(seconds: 2))
        let samples = [
            ObjectTracker.Sample(time: Time(seconds: 2), rect: Rect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)),
            ObjectTracker.Sample(time: Time(seconds: 4), rect: Rect(x: 0.5, y: 0.1, width: 0.2, height: 0.2)),
            ObjectTracker.Sample(time: Time(seconds: 90), rect: Rect(x: 0.9, y: 0.1, width: 0.2, height: 0.2)),
        ]
        let keys = try #require(ObjectTracker.keyframes(samples, in: clip))
        #expect(keys.keys.count == 2)
        #expect(abs(keys.value(at: Time(seconds: 1)).x - 0.3) < 0.01)
        let round = ObjectTracker.rect(of: ObjectTracker.visionBox(Rect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)))
        #expect(abs(round.y - 0.2) < 1e-9 && abs(round.x - 0.1) < 1e-9 && abs(round.height - 0.4) < 1e-9)
    }

    @Test("A bright square moving right is followed")
    func followsSquare() async throws {
        let folder = try TestMedia.folder()
        let url = folder.appending(path: "square.mov")
        let (w, h, fps) = (320, 180, Int32(15))
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoEncoderSpecificationKey: TestMedia.softwareEncoder, AVVideoWidthKey: w,
                AVVideoHeightKey: h,
            ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
            ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
            let b = try #require(buffer)
            CVPixelBufferLockBaseAddress(b, [])
            let base = try #require(CVPixelBufferGetBaseAddress(b)).assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(b)
            for y in 0..<h {
                for x in 0..<w {
                    let inside = x >= 20 + i * 6 && x < 60 + i * 6 && y >= 70 && y < 110
                    let v: UInt8 = inside ? 255 : 30
                    for k in 0..<3 { base[y * stride + x * 4 + k] = v }
                    base[y * stride + x * 4 + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(b, [])
            adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        let start = Rect(x: 20.0 / 320, y: 70.0 / 180, width: 40.0 / 320, height: 40.0 / 180)
        let result = try await ObjectTracker.track(
            url, from: start, at: .zero, until: Time(seconds: 1.8), interval: Time(value: 1, timescale: 5))
        let last = try #require(result.samples.last)
        #expect(result.samples.count >= 4)
        #expect(last.rect.x > start.x + 0.25)  // moved right by roughly 0.45
        #expect(abs(last.rect.y - start.y) < 0.1)
    }
}

@Suite("Text and captions")
struct TextAndCaptionTests {
    @Test("Word-by-word counts whole words")
    func words() {
        #expect(TextRenderer.wordEnd("one two three", shown: 0) == 0)
        #expect(TextRenderer.wordEnd("one two three", shown: 1) == 3)
        #expect(TextRenderer.wordEnd("one two three", shown: 2) == 7)
        #expect(TextRenderer.wordEnd("one two three", shown: 3) == 13)
        let title = Title(text: "one two three", animationIn: .wordByWord, animationDuration: Time(seconds: 1))
        let early = TextRenderer.title(title, offset: Time(seconds: 0.1), duration: Time(seconds: 4), height: 200)
        let late = TextRenderer.title(title, offset: Time(seconds: 2), duration: Time(seconds: 4), height: 200)
        #expect(early.image.extent.width == late.image.extent.width)  // laid out the same, drawn in part
        let pop = Title(text: "x", animationIn: .pop, animationDuration: Time(seconds: 1))
        #expect(TextRenderer.title(pop, offset: Time(seconds: 0.5), duration: Time(seconds: 4), height: 200).scale != 1)
        let blur = Title(text: "x", animationIn: .blurIn, animationDuration: Time(seconds: 1))
        #expect(TextRenderer.title(blur, offset: .zero, duration: Time(seconds: 4), height: 200).blur > 0)
    }

    @Test("A gradient fills the letters from one colour to the other")
    func gradient() {
        var style = TextStyle(size: 0.5)
        style.weight = .heavy
        style.gradient = TextGradient(from: RGBA(red: 1, green: 0, blue: 0), to: RGBA(red: 0, green: 0, blue: 1), angle: 0)
        let image = TextRenderer.image("MMMM", style: style, height: 200)
        let e = image.extent
        func colour(near x: Double) -> [Double] {
            // The first opaque pixel along the middle rows around x.
            for dx in 0..<20 {
                for y in stride(from: Int(e.height * 0.35), to: Int(e.height * 0.65), by: 2) {
                    let p = pixel(image, Int(e.width * x) + dx, y)
                    if p[3] > 0.95 { return p }
                }
            }
            return [0, 0, 0, 0]
        }
        let left = colour(near: 0.05), right = colour(near: 0.85)
        #expect(left[0] > left[2])
        #expect(right[2] > right[0])
    }

    @Test("Presets set the look and keep how cues are split")
    func presets() {
        var style = CaptionStyle()
        style.maxWords = 3
        style.placement = .top
        for preset in CaptionPreset.allCases {
            var s = style
            preset.apply(to: &s)
            #expect(s.maxWords == 3 && s.placement == .top && s.preset == preset.rawValue)
        }
        var karaoke = style
        CaptionPreset.karaoke.apply(to: &karaoke)
        #expect(karaoke.highlight != nil && karaoke.highlightSpoken == true)
        var boxed = style
        CaptionPreset.boxed.apply(to: &boxed)
        #expect(boxed.text.box != nil && boxed.highlight == nil)
    }

    @Test("SRT, VTT and ASS parse into the same cues; malformed input throws or is skipped, never crashes")
    func importing() throws {
        let srt = "1\n00:00:01,000 --> 00:00:02,500\nHello there\n\n2\n00:00:03,000 --> 00:00:04,000\nBye\n"
        let vtt = "WEBVTT\n\n00:01.000 --> 00:02.500\nHello there\n\n00:03.000 --> 00:04.000\nBye\n"
        let ass = """
            [Script Info]
            ScriptType: v4.00+

            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            Dialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,{\\an8}Hello there
            Dialogue: 0,0:00:03.00,0:00:04.00,Default,,0,0,0,,Bye
            """
        let expected = try CaptionFiles.parse(srt)
        #expect(expected.count == 2)
        #expect(try CaptionFiles.parse(vtt) == expected)
        let parsed = try CaptionFiles.parse(ass)
        #expect(parsed.map(\.text) == ["Hello there", "Bye"])
        #expect(parsed.map(\.range) == expected.map(\.range))
        _ = try? CaptionFiles.parse(String(repeating: "\u{0}\n-->\n", count: 1000))
        _ = try? CaptionFiles.parse("[Events]\nFormat: Start\nDialogue: x")
    }
}

@Suite("Colour and effect ops")
struct ColorOpTests {
    @Test("grade takes hue curves; stylised effects, luma key and noise reduction are effect types")
    func effects() async throws {
        let (_, project, _) = try await makeProject(level: 128)
        try await edit(
            project,
            [
                ["op": "effect", "clips": "all", "type": "grade", "params": ["hue_curves": ["hue_vs_sat": [[0, 0.2], [0.5, 0.5]]]]],
                ["op": "effect", "clips": "all", "type": "glow", "params": ["amount": 0.7, "size": 0.3]],
                ["op": "effect", "clips": "all", "type": "luma_key", "params": ["amount": 0.3, "option": "bright"]],
                ["op": "effect", "clips": "all", "type": "noise_reduction", "params": ["amount": 0.4]],
                ["op": "effect", "clips": "all", "type": "mirror", "params": ["option": "quad"]],
            ])
        let p = try VideoAgent.load(project)
        let kinds = p.tracks[0].clips[0].effects.map(\.kind)
        guard case .grade(let g) = kinds[0] else { Issue.record("no grade"); return }
        #expect(g.hueCurves?.hueVsSat.count == 2)
        guard case .stylize(let key) = kinds[2] else { Issue.record("no key"); return }
        #expect(key.kind == .lumaKey && key.option == "bright" && key.amount == 0.3)
        #expect(kinds.count == 5)
        await #expect(throws: FolioError.self) {
            _ = try await edit(project, [["op": "effect", "clips": "all", "type": "glow", "params": ["option": "x"]]])
        }
        await #expect(throws: FolioError.self) {
            _ = try await edit(project, [["op": "effect", "clips": "all", "type": "mirror", "params": ["option": "diagonal"]]])
        }
        try await edit(project, [["op": "remove_effect", "clips": "all", "type": "glow"]])
        #expect(try VideoAgent.load(project).tracks[0].clips[0].effects.count == 4)
    }

    @Test("A stylised effect renders in a preview")
    func render() async throws {
        let (_, project, _) = try await makeProject(level: 100)
        try await edit(project, [["op": "effect", "clips": "all", "type": "invert"]])
        let (png, _) = try await VideoAgent.preview(project, times: [0.5], maxDimension: 160)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = CIImage(cgImage: try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)))
        #expect(pixel(image, 80, 45)[0] > 0.5)  // 100/255 is inverted to bright
    }

    @Test("manage_masks adds, lists, keyframes, limits an effect, and removes")
    func masks() async throws {
        let (_, project, _) = try await makeProject(level: 128)
        let added = try await edit(
            project,
            [
                ["op": "effect", "clips": "all", "type": "grade", "params": ["saturation": 0.2]],
                [
                    "op": "manage_masks", "action": "add", "clip": ["track": "V1", "index": 0], "kind": "ellipse",
                    "rect": [0.3, 0.3, 0.4, 0.4],
                    "feather": 0.02, "effects": ["grade"], "name": "face",
                ],
            ])
        let id = try #require((added["results"] as? [[String: Any]])?.last?["mask"] as? String)
        var p = try VideoAgent.load(project)
        var clip = p.tracks[0].clips[0]
        #expect(clip.masks?.count == 1 && clip.masks?[0].target == .effects)
        #expect(clip.effects[0].maskIDs?.map(\.description) == [id])
        try await edit(
            project,
            [
                [
                    "op": "manage_masks", "action": "update", "clip": ["track": "V1", "index": 0], "mask": "face",
                    "rect": [0.5, 0.3, 0.4, 0.4], "at": 1,
                ],
                ["op": "manage_masks", "action": "update", "clip": ["track": "V1", "index": 0], "mask": "face", "invert": true],
            ])
        clip = try VideoAgent.load(project).tracks[0].clips[0]
        #expect(clip.masks?[0].rect.isAnimated == true && clip.masks?[0].invert == true)
        // The grade op keeps its mask link when re-sent.
        try await edit(project, [["op": "effect", "clips": "all", "type": "grade", "params": ["saturation": 0.5]]])
        #expect(try VideoAgent.load(project).tracks[0].clips[0].effects[0].maskIDs?.count == 1)
        let listed = try await edit(project, [["op": "manage_masks", "action": "list", "clip": ["track": "V1", "index": 0]]])
        let masks = try #require(((listed["results"] as? [[String: Any]])?.first?["masks"]) as? [[String: Any]])
        #expect(masks.first?["effects"] as? [String] == ["grade"])
        await #expect(throws: FolioError.self) {
            _ = try await edit(project, [["op": "manage_masks", "action": "track", "clip": ["track": "V1", "index": 0], "mask": "nope"]])
        }
        try await edit(project, [["op": "manage_masks", "action": "remove", "clip": ["track": "V1", "index": 0], "mask": id]])
        p = try VideoAgent.load(project)
        #expect(p.tracks[0].clips[0].masks == nil && p.tracks[0].clips[0].effects[0].maskIDs == nil)
    }

    @Test("A layer mask cuts the picture in a preview; polygons come from points")
    func layerMask() async throws {
        let (_, project, _) = try await makeProject(level: 200)
        try await edit(
            project,
            [
                [
                    "op": "manage_masks", "action": "add", "clip": ["track": "V1", "index": 0],
                    "points": [[0.2, 0.2], [0.8, 0.2], [0.5, 0.8]],
                ]
            ])
        let mask = try #require(try VideoAgent.load(project).tracks[0].clips[0].masks?.first)
        #expect(mask.kind == .polygon && mask.points.count == 3 && mask.target == .layer)
        let (png, _) = try await VideoAgent.preview(project, times: [0.5], maxDimension: 160)
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = CIImage(cgImage: try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)))
        #expect(pixel(image, 80, 40)[0] > 0.6)  // inside the triangle
        #expect(pixel(image, 5, 85)[0] < 0.1)  // outside it
    }

    @Test("add_texts places several at once; update_text changes one")
    func texts() async throws {
        let (_, project, _) = try await makeProject(level: 100)
        let r = try await edit(
            project,
            [
                [
                    "op": "add_texts", "style": ["weight": "heavy", "gradient": ["from": "#FF0000", "to": "#0000FF"]],
                    "texts": [
                        ["text": "One", "at": 0, "duration": 1, "placement": "top", "animation_in": "pop"],
                        [
                            "text": "Two words", "at": 1, "duration": 1, "animation_in": "word_by_word",
                            "style": ["size": 0.1, "tracking": 0.05],
                        ],
                    ],
                ]
            ])
        let clips = try #require(((r["results"] as? [[String: Any]])?.first?["clips"]) as? [String])
        #expect(clips.count == 2)
        var p = try VideoAgent.load(project)
        guard case .title(let one) = p.clip(ClipID(UUID(uuidString: clips[0])!))!.content else { Issue.record("not a title"); return }
        #expect(one.style.gradient?.to.blue == 1 && one.animationIn == .pop && one.style.weight == .heavy)
        #expect(p.clip(ClipID(UUID(uuidString: clips[0])!))!.transform.position.value.y < 0)
        try await edit(
            project,
            [
                [
                    "op": "update_text", "clip": clips[1], "text": "Three words now",
                    "style": ["gradient": NSNull(), "color": "#00FF00", "line_spacing": 0.2], "animation_out": "blur_in",
                ]
            ])
        p = try VideoAgent.load(project)
        guard case .title(let two) = p.clip(ClipID(UUID(uuidString: clips[1])!))!.content else { Issue.record("not a title"); return }
        #expect(two.text == "Three words now" && two.style.gradient == nil && two.style.size == 0.1 && two.animationOut == .blurIn)
        await #expect(throws: FolioError.self) {
            _ = try await edit(project, [["op": "update_text", "clip": ["track": "V1", "index": 0], "text": "x"]])
        }
        await #expect(throws: FolioError.self) {
            _ = try await edit(project, [["op": "update_text", "clip": clips[1], "style": ["colour": "red"]]])
        }
    }

    @Test("Caption presets apply, and subtitle files import as cues")
    func captions() async throws {
        let (folder, project, _) = try await makeProject(level: 100)
        let srt = folder.appending(path: "a.srt")
        try "1\n00:00:00,500 --> 00:00:01,000\nFirst\n\n2\n00:00:01,000 --> 00:00:01,800\nSecond\n".write(
            to: srt, atomically: true, encoding: .utf8)
        let r = try await edit(
            project,
            [
                ["op": "import_captions", "path": srt.path, "preset": "karaoke"],
                ["op": "caption_preset", "preset": "boxed", "style": ["size": 0.06]],
            ])
        let p = try VideoAgent.load(project)
        #expect(p.captions[0].cues.map(\.text) == ["First", "Second"])
        #expect(p.captions[0].style.preset == "boxed" && p.captions[0].style.text.size == 0.06 && p.captions[0].style.text.box != nil)
        #expect((r["results"] as? [[String: Any]])?.first?["cues"] as? Int == 2)
        let ass = folder.appending(path: "b.ass")
        try
            "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:00.00,0:00:00.40,Default,,0,0,0,,Late\n"
            .write(to: ass, atomically: true, encoding: .utf8)
        try await edit(project, [["op": "import_captions", "path": ass.path, "offset_s": 1.2]])
        #expect(try VideoAgent.load(project).captions[0].cues.last?.text == "Late")
        let bad = folder.appending(path: "c.txt")
        try "hi".write(to: bad, atomically: true, encoding: .utf8)
        await #expect(throws: FolioError.self) { _ = try await edit(project, [["op": "import_captions", "path": bad.path]]) }
        await #expect(throws: FolioError.self) { _ = try await edit(project, [["op": "caption_preset", "preset": "neon"]]) }
    }

    @Test("match_color grades a dark clip toward a bright reference, and inspect_color reads the frame")
    func matchAndInspect() async throws {
        let folder = try TestMedia.folder()
        let dark = try await TestMedia.video(in: folder, seconds: 1, width: 160, height: 90, level: 50, name: "dark.mov")
        let bright = try await TestMedia.video(in: folder, seconds: 1, width: 160, height: 90, level: 180, name: "bright.mov")
        let project = folder.appending(path: "m.folio-video")
        _ = try await VideoAgent.create(project, sources: [dark, bright], request: Data())
        try await edit(project, [["op": "append", "source": "bright.mov", "track": "V1"]])
        let mean = { (json: Data) throws -> Double in
            try #require(((try object(json)["channels"] as? [String: Any])?["luma"] as? [String: Any])?["mean"] as? Double)
        }
        let brightClip = try VideoAgent.load(project).tracks[0].clips[1].id.description
        let beforeMean = try mean(try await VideoAgent.inspectColor(project, time: 0.5, clip: nil, image: false).json)
        let reference = try mean(try await VideoAgent.inspectColor(project, time: 1.5, clip: brightClip, image: false).json)
        #expect(reference > beforeMean + 0.3)
        let r = try await edit(
            project, [["op": "match_color", "clip": ["track": "V1", "index": 0], "reference": ["clip": ["track": "V1", "index": 1]]]])
        #expect((r["results"] as? [[String: Any]])?.first?["method"] as? String == "stats")
        let inspected = try await VideoAgent.inspectColor(project, time: 0.5, clip: nil, image: true)
        #expect(inspected.png?.starts(with: [0x89, 0x50]) == true)
        #expect(abs(try mean(inspected.json) - reference) < 0.06)
    }
}
