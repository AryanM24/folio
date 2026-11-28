import AppKit
import CoreImage
import FolioKit
import PDFKit
import Vision

/// Scan to searchable PDF: photos of documents become flat, clean, upright pages with an
/// OCR text layer.
///
/// Per image: Vision finds the document's corners (`DetectDocumentSegmentationRequest`),
/// `CIPerspectiveCorrection` flattens it, an enhance filter evens out the paper, OCR picks
/// the orientation that reads (see ``TextRecognizer/recognizeAnyOrientation(_:)``), and the
/// upright image becomes a page sized to the user's paper with the text layer on top.
nonisolated enum Scanner {
    enum Filter: String, CaseIterable, Sendable {
        case color, grayscale, bw

        var title: String {
            switch self {
            case .color: "Color"
            case .grayscale: "Grayscale"
            case .bw: "Black and white"
            }
        }
    }

    /// Longest side of the stored image: about 270 dpi on Letter or A4.
    static let maxPixels: CGFloat = 3000
    /// Segmentations Vision is less sure of than this are ignored (the photo is used whole).
    static let minConfidence: Float = 0.5

    /// One scanned page from `image`.
    static func page(from image: CGImage, filter: Filter) async throws -> PDFPage {
        let document = try await DetectDocumentSegmentationRequest().perform(on: image)
        let corners = document.flatMap { found -> [CGPoint]? in
            guard found.confidence >= minConfidence else { return nil }
            let size = CGSize(width: image.width, height: image.height)
            return [found.topLeft, found.topRight, found.bottomRight, found.bottomLeft].map {
                CGPoint(x: $0.x * size.width, y: $0.y * size.height)
            }
        }
        let flat = try await Background.run { () -> CGImage in
            guard let result = cleaned(image, corners: corners, filter: filter) else {
                throw FolioError("Folio couldn't process this image.")
            }
            return result
        }
        let (lines, orientation) = try await TextRecognizer.recognizeAnyOrientation(flat)
        return try await Background.run {
            guard let page = makePage(flat, turned: orientation, lines: lines) else {
                throw FolioError("Folio couldn't make a page from this image.")
            }
            return Unchecked(value: page)
        }.value
    }

    /// One PDF from image files, in order.
    static func document(from urls: [URL], filter: Filter) async throws -> PDFDocument {
        let result = PDFDocument()
        for url in urls {
            guard let image = try await Background.run({ Unchecked(value: PageFactory.image(at: url)) }).value else {
                throw FolioError("“\(url.lastPathComponent)” couldn't be read as an image.")
            }
            let page = try await self.page(from: image, filter: filter)
            result.insert(page, at: result.pageCount)
        }
        return result
    }

    /// Perspective-corrected (when `corners` is given: top-left, top-right, bottom-right,
    /// bottom-left in pixels, origin bottom-left), enhanced and scaled down.
    static func cleaned(_ image: CGImage, corners: [CGPoint]?, filter: Filter) -> CGImage? {
        var picture = CIImage(cgImage: image)
        if let corners, corners.count == 4, let correction = CIFilter(name: "CIPerspectiveCorrection") {
            correction.setValue(picture, forKey: kCIInputImageKey)
            for (key, point) in zip(["inputTopLeft", "inputTopRight", "inputBottomRight", "inputBottomLeft"], corners) {
                correction.setValue(CIVector(cgPoint: point), forKey: key)
            }
            if let output = correction.outputImage, output.extent.width > 64, output.extent.height > 64 { picture = output }
        }
        if let enhancer = CIFilter(name: "CIDocumentEnhancer") {
            enhancer.setValue(picture, forKey: kCIInputImageKey)
            if let output = enhancer.outputImage { picture = output }
        }
        if filter != .color {
            picture = picture.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0, kCIInputContrastKey: 1.1])
        }
        if filter == .bw, let threshold = CIFilter(name: "CIColorThreshold") {
            threshold.setValue(picture, forKey: kCIInputImageKey)
            threshold.setValue(0.55, forKey: "inputThreshold")
            if let output = threshold.outputImage { picture = output }
        }
        let extent = picture.extent.integral
        let shrink = min(1, maxPixels / max(extent.width, extent.height))
        if shrink < 1 { picture = picture.transformed(by: CGAffineTransform(scaleX: shrink, y: shrink)) }
        picture = picture.transformed(by: CGAffineTransform(translationX: -picture.extent.minX, y: -picture.extent.minY))
        return CIContext().createCGImage(picture, from: picture.extent.integral)
    }

    /// A page showing `image` turned upright, filling a page fitted to the user's paper,
    /// with `lines` (normalised in the upright image) as an invisible text layer.
    /// The image is embedded as JPEG.
    static func makePage(_ image: CGImage, turned orientation: CGImagePropertyOrientation, lines: [TextRecognizer.Line]) -> PDFPage? {
        var picture = CIImage(cgImage: image).oriented(orientation)
        picture = picture.transformed(by: CGAffineTransform(translationX: -picture.extent.minX, y: -picture.extent.minY))
        guard let upright = CIContext().createCGImage(picture, from: picture.extent),
            let jpeg = Rasterizer.encode(upright, as: .jpeg, quality: 0.8),
            let provider = CGDataProvider(data: jpeg as CFData),
            let embedded = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let paper = PageFactory.paper(PageFactory.defaultPaper, orientedFor: upright)
        let size = Geometry.aspectFit(CGSize(width: upright.width, height: upright.height), in: paper).size
        let media = CGRect(origin: .zero, size: CGSize(width: size.width.rounded(), height: size.height.rounded()))
        guard let page = PageFactory.render(mediaBox: media, draw: { $0.draw(embedded, in: media) }) else { return nil }
        return lines.isEmpty ? page : TextRecognizer.addingTextLayer(to: page, lines: lines) ?? page
    }
}
