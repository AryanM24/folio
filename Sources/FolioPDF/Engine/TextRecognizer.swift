import AppKit
import PDFKit
import Vision

/// "Recognize Text": OCR with Vision, written back as an invisible text layer.
///
/// The page is rebuilt with its original content plus each recognised line drawn in
/// PDF text render mode 3 (invisible), sized and stretched to cover the words it
/// came from. The page looks exactly the same, but its text can now be selected,
/// copied, searched and extracted like any other PDF text, by Folio and by every
/// other PDF reader.
nonisolated enum TextRecognizer {
    /// One recognised line. `box` is normalised to the page's media box (0…1, origin
    /// bottom-left), which is what Vision returns for an image of the whole media box.
    struct Line: Sendable, Equatable {
        let text: String
        let box: CGRect
    }

    /// Two pixels per point is enough for Vision's accurate model on body text.
    static let scale: CGFloat = 2

    /// Recognises the text in `image`. Runs on Vision's own queues, off the caller.
    static func recognize(_ image: CGImage) async throws -> [Line] {
        try await recognizeAnyOrientation(image).lines
    }

    /// Recognises `image` and works out which way up it reads.
    ///
    /// Vision reads turned text, but its plain bounding boxes then cover the words without
    /// saying which way they run, so a text layer drawn from them would run the wrong way.
    /// Each observation's quadrilateral does say: its top edge runs along the text. The
    /// direction most characters run in gives the page's orientation, and every line's
    /// corners are mapped into that upright frame. Boxes are normalised in the upright frame.
    static func recognizeAnyOrientation(_ image: CGImage) async throws -> (lines: [Line], orientation: CGImagePropertyOrientation) {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let observations = try await request.perform(on: image)
        let size = CGSize(width: image.width, height: image.height)
        func pixels(_ point: NormalizedPoint) -> CGPoint { CGPoint(x: point.x * size.width, y: point.y * size.height) }

        var found: [(text: String, corners: [CGPoint])] = []
        var votes: [CGImagePropertyOrientation: Int] = [:]
        for observation in observations {
            guard let text = observation.topCandidates(1).first?.string, !text.isEmpty else { continue }
            let corners = [observation.topLeft, observation.topRight, observation.bottomRight, observation.bottomLeft].map(pixels)
            let dx = corners[1].x - corners[0].x, dy = corners[1].y - corners[0].y
            let direction: CGImagePropertyOrientation = abs(dx) >= abs(dy) ? (dx >= 0 ? .up : .down) : (dy > 0 ? .right : .left)
            votes[direction, default: 0] += text.count
            found.append((text, corners))
        }
        let orientation = votes.max { $0.value < $1.value }?.key ?? .up
        let (toRaw, upright) = uprightFrame(size, orientation)
        let toUpright = toRaw.inverted()
        let lines = found.map { text, corners -> Line in
            let points = corners.map { $0.applying(toUpright) }
            let xs = points.map(\.x), ys = points.map(\.y)
            let box = CGRect(
                x: (xs.min() ?? 0) / upright.width, y: (ys.min() ?? 0) / upright.height,
                width: ((xs.max() ?? 0) - (xs.min() ?? 0)) / upright.width, height: ((ys.max() ?? 0) - (ys.min() ?? 0)) / upright.height)
            return Line(text: text, box: box)
        }
        return (lines, orientation)
    }

    /// `page` with an OCR text layer, or `page` itself when no text is found. Rendering and
    /// rebuilding run on a GCD thread; recognition on Vision's queues. `page` must not be
    /// in a document another thread is using.
    static func searchable(_ page: PDFPage) async throws -> PDFPage {
        let box = Unchecked(value: page)
        guard let image = try await Background.run({ Rasterizer.raster(box.value, scale: scale, annotations: false) }) else {
            return page
        }
        let (lines, orientation) = try await recognizeAnyOrientation(image)
        guard !lines.isEmpty else { return page }
        return try await Background.run { addingTextLayer(to: box.value, lines: lines, orientation: orientation) } ?? page
    }

    /// A copy of `page` with `lines` added as invisible, selectable text. `orientation` is
    /// how the page's media box must turn for the lines to read upright (see
    /// ``recognizeAnyOrientation(_:)``): each line is drawn turned the same way, over its words.
    static func addingTextLayer(to page: PDFPage, lines: [Line], orientation: CGImagePropertyOrientation = .up) -> PDFPage? {
        let media = page.bounds(for: .mediaBox)
        let (toMedia, upright) = uprightFrame(media.size, orientation)
        return PageRebuilder.rebuild(page) { context in
            context.saveGState()
            context.translateBy(x: media.minX, y: media.minY)
            context.concatenate(toMedia)
            context.setTextDrawingMode(.invisible)
            for line in lines {
                draw(line, in: context, media: CGRect(origin: .zero, size: upright))
            }
            context.restoreGState()
        }
    }

    /// The transform from the turned (upright) frame to the raw frame of `size`, both
    /// origin bottom-left, and the upright frame's size. EXIF semantics: `.right` means
    /// the raw image must turn 90° clockwise to read.
    static func uprightFrame(_ size: CGSize, _ orientation: CGImagePropertyOrientation) -> (CGAffineTransform, CGSize) {
        let (w, h) = (size.width, size.height)
        switch orientation {
        case .right: return (CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: w, ty: 0), CGSize(width: h, height: w))
        case .left: return (CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: h), CGSize(width: h, height: w))
        case .down: return (CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h), size)
        default: return (.identity, size)
        }
    }

    /// Draws one line so its glyphs span the recognised box: font size from the box
    /// height, then a horizontal scale so the width matches. Selection highlights then
    /// sit on top of the visible words.
    private static func draw(_ line: Line, in context: CGContext, media: CGRect) {
        let rect = CGRect(
            x: media.minX + line.box.minX * media.width,
            y: media.minY + line.box.minY * media.height,
            width: line.box.width * media.width,
            height: line.box.height * media.height
        )
        guard rect.height > 1, rect.width > 1 else { return }
        let font = NSFont.systemFont(ofSize: rect.height * 0.8)
        let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: [.font: font]))
        let width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
        guard width > 0 else { return }
        context.textMatrix = CGAffineTransform(scaleX: rect.width / width, y: 1)
        context.textPosition = CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.2)
        CTLineDraw(ctLine, context)
    }
}
