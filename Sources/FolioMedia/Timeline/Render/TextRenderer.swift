import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Synchronization

/// Titles and burned-in captions, drawn with `CIAttributedTextImageGenerator`.
///
/// Text is laid out once per (text, style, size) and cached, never per frame. Sizes in
/// `TextStyle` are fractions of the frame height, so passing the render height keeps 4K
/// text sharp and a half-size preview cheap.
nonisolated enum TextRenderer {
    /// A title as it looks `offset` into its clip.
    struct TitleFrame {
        var image: CIImage
        var opacity = 1.0
        /// Added to the clip's position, in canvas fractions (y down).
        var shift = Vec2.zero
        var scale = 1.0
        /// Gaussian blur radius as a fraction of the frame height.
        var blur = 0.0
    }

    private static let cache = Mutex<[String: UncheckedSendable<CIImage>]>([:])

    /// `text` in `style`, for a frame `height` pixels tall, with its box, at the origin.
    /// Characters from `visibleCount` on are laid out but not drawn (typewriter), and
    /// `highlight` recolours one range (the word being spoken).
    static func image(
        _ text: String, style: TextStyle, height: Double, visibleCount: Int? = nil, highlight: (range: NSRange, color: RGBA)? = nil
    ) -> CIImage {
        let key = "\(text)|\(style)|\(height)|\(visibleCount ?? -1)|\(highlight.map { "\($0.range)\($0.color)" } ?? "")"
        if let hit = cache.withLock({ $0[key] }) { return hit.value }
        let image = draw(text, style: style, height: height, visibleCount: visibleCount, highlight: highlight)
        cache.withLock {
            if $0.count > 256 { $0.removeAll() }
            $0[key] = UncheckedSendable(image)
        }
        return image
    }

    private static func draw(
        _ text: String, style: TextStyle, height: Double, visibleCount: Int?, highlight: (range: NSRange, color: RGBA)?
    ) -> CIImage {
        guard let gradient = style.gradient else {
            return drawSolid(text, style: style, height: height, visibleCount: visibleCount, highlight: highlight)
        }
        // The letters as a stencil (same layout, white, no shadow or box), filled with the gradient and laid over the usual drawing.
        var plain = style
        plain.gradient = nil
        plain.color = gradient.from
        let base = drawSolid(text, style: plain, height: height, visibleCount: visibleCount, highlight: highlight)
        var stencilStyle = plain
        stencilStyle.color = .white
        stencilStyle.shadow = nil
        stencilStyle.box = nil
        stencilStyle.stroke = nil
        let stencil = drawSolid(text, style: stencilStyle, height: height, visibleCount: visibleCount, highlight: nil)
        let e = stencil.extent
        guard !e.isEmpty, !base.extent.isEmpty else { return base }
        // Where the letters sit inside the base drawing (a box or shadow grows it).
        let inset = CGPoint(x: (base.extent.width - e.width) / 2, y: (base.extent.height - e.height) / 2)
        let angle: Double = gradient.angle * .pi / 180
        let dx: Double = cos(angle), dy: Double = -sin(angle)
        let reachX: Double = abs(e.width * cos(angle)), reachY: Double = abs(e.height * sin(angle))
        let half: Double = (reachX + reachY) / 2
        let g = CIFilter.linearGradient()
        g.point0 = CGPoint(x: e.midX - dx * half, y: e.midY - dy * half)
        g.point1 = CGPoint(x: e.midX + dx * half, y: e.midY + dy * half)
        g.color0 = gradient.from.ciColor
        g.color1 = gradient.to.ciColor
        guard let ramp = g.outputImage else { return base }
        let filled = ramp.cropped(to: e).applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: stencil])
        return filled.transformed(by: CGAffineTransform(translationX: inset.x - e.minX, y: inset.y - e.minY)).composited(over: base)
    }

    private static func drawSolid(
        _ text: String, style: TextStyle, height: Double, visibleCount: Int?, highlight: (range: NSRange, color: RGBA)?
    ) -> CIImage {
        let size = max(1, style.size * height)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment =
            switch style.alignment {
            case .leading: .left
            case .center: .center
            case .trailing: .right
            }
        paragraph.lineSpacing = style.lineSpacing * size
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(style, size: size),
            .foregroundColor: style.color.nsColor,
            .kern: style.letterSpacing * size,
            .paragraphStyle: paragraph,
        ]
        if let stroke = style.stroke {
            attributes[.strokeColor] = stroke.color.nsColor
            // Negative: stroke and fill. Percent of the font size.
            attributes[.strokeWidth] = -stroke.width * 100
        }
        if let shadow = style.shadow {
            let s = NSShadow()
            s.shadowColor = shadow.color.nsColor
            s.shadowBlurRadius = shadow.radius * size
            s.shadowOffset = NSSize(width: shadow.offset.x * size, height: -shadow.offset.y * size)
            attributes[.shadow] = s
        }
        let string = NSMutableAttributedString(string: text, attributes: attributes)
        let length = string.length
        if let highlight, NSMaxRange(highlight.range) <= length {
            string.addAttribute(.foregroundColor, value: highlight.color.nsColor, range: highlight.range)
        }
        if let visibleCount {
            let hidden = NSRange(location: min(length, (text.prefix(visibleCount) as Substring).utf16.count), length: 0)
            let range = NSRange(location: hidden.location, length: length - hidden.location)
            string.addAttributes([.foregroundColor: NSColor.clear, .strokeColor: NSColor.clear], range: range)
            string.removeAttribute(.shadow, range: range)
        }
        let generator = CIFilter.attributedTextImageGenerator()
        generator.text = string
        generator.scaleFactor = 1
        guard var image = generator.outputImage, !image.extent.isEmpty else { return CIImage.empty() }
        if let box = style.box {
            let pad = box.padding * size
            let rect = image.extent.insetBy(dx: -pad, dy: -pad)
            let shape = CIFilter.roundedRectangleGenerator()
            shape.extent = rect
            shape.radius = Float(box.cornerRadius * size)
            shape.color = box.color.ciColor
            if let fill = shape.outputImage { image = image.composited(over: fill) }
        }
        return image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    private static func font(_ style: TextStyle, size: Double) -> NSFont {
        if let name = style.fontName, let named = NSFont(name: name, size: size) { return named }
        let weight: NSFont.Weight =
            switch style.weight {
            case .regular: .regular
            case .medium: .medium
            case .semibold: .semibold
            case .bold: .bold
            case .heavy: .heavy
            }
        return NSFont.systemFont(ofSize: size, weight: weight)
    }

    // MARK: Titles

    /// The title `offset` into a clip `duration` long, with its in and out animations.
    static func title(_ title: Title, offset: Time, duration: Time, height: Double) -> TitleFrame {
        let length = min(title.animationDuration.seconds, duration.seconds / 2)
        let t = offset.seconds, total = duration.seconds
        var frame = TitleFrame(image: CIImage.empty())
        var visible: Int?
        let count = title.text.count
        for (animation, progress) in [
            (title.animationIn, length > 0 ? t / length : 1), (title.animationOut, length > 0 ? (total - t) / length : 1),
        ] where animation != .none && progress < 1 {
            let p = Interpolation.easeOut.curve(min(1, max(0, progress)))
            switch animation {
            case .none: break
            case .fade: frame.opacity *= p
            case .slideUp:
                frame.shift.y += (1 - p) * 0.1
                frame.opacity *= p
            case .slideDown:
                frame.shift.y -= (1 - p) * 0.1
                frame.opacity *= p
            case .scale:
                frame.scale *= 0.6 + 0.4 * p
                frame.opacity *= p
            case .typewriter: visible = min(visible ?? count, Int((Double(count) * p).rounded()))
            case .wordByWord:
                visible = min(visible ?? count, wordEnd(title.text, shown: Int((Double(wordCount(title.text)) * p).rounded(.up))))
            case .pop:
                // Overshoots by about 12 % on the way in, then settles.
                frame.scale *= 0.5 + 0.5 * p + 0.12 * sin(.pi * p)
                frame.opacity *= min(1, p * 3)
            case .blurIn:
                frame.blur += (1 - p) * 0.03
                frame.opacity *= p
            case .slideLeft:
                frame.shift.x += (1 - p) * 0.1
                frame.opacity *= p
            case .slideRight:
                frame.shift.x -= (1 - p) * 0.1
                frame.opacity *= p
            }
        }
        frame.image = image(title.text, style: title.style, height: height, visibleCount: visible)
        return frame
    }

    private static func wordCount(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    /// The character count that shows the first `shown` words.
    static func wordEnd(_ text: String, shown: Int) -> Int {
        guard shown > 0 else { return 0 }
        var words = 0, inWord = false
        for (i, c) in text.enumerated() {
            if c.isWhitespace {
                if inWord {
                    words += 1
                    inWord = false
                    if words == shown { return i }
                }
            } else {
                inWord = true
            }
        }
        return text.count
    }

    // MARK: Captions

    /// Every burned-in caption showing at `time`, placed on a canvas of `size`.
    static func captions(_ scene: RenderScene, at time: Time, size: CGSize) -> CIImage? {
        var result: CIImage?
        for (style, cues) in scene.captions {
            guard let cue = cues.first(where: { $0.range.contains(time) }) else { continue }
            var highlight: (NSRange, RGBA)?
            if let color = style.highlight, let i = cue.words.firstIndex(where: { $0.range.contains(time) }) {
                highlight = wordRange(cue, index: i).map {
                    // Karaoke keeps the words already spoken lit.
                    (style.highlightSpoken == true ? NSRange(location: 0, length: NSMaxRange($0)) : $0, color)
                }
            }
            let text = image(cue.text, style: style.text, height: size.height, highlight: highlight)
            let margin = style.margin * size.height
            let y = style.placement == .bottom ? margin : size.height - margin - text.extent.height
            let placed = text.transformed(
                by: CGAffineTransform(translationX: ((size.width - text.extent.width) / 2).rounded(), y: y.rounded()))
            result = result.map { placed.composited(over: $0) } ?? placed
        }
        return result
    }

    /// Where word `index` of `cue` sits in its text, found left to right.
    private static func wordRange(_ cue: ResolvedCue, index: Int) -> NSRange? {
        let text = cue.text as NSString
        var cursor = 0
        for (i, word) in cue.words.enumerated() {
            let found = text.range(of: word.text, range: NSRange(location: cursor, length: text.length - cursor))
            guard found.location != NSNotFound else { return nil }
            if i == index { return found }
            cursor = NSMaxRange(found)
        }
        return nil
    }
}

nonisolated extension RGBA {
    var ciColor: CIColor {
        CIColor(red: red, green: green, blue: blue, alpha: alpha, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
    }
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}
