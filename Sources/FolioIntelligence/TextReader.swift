import AppKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// The readable text of a file, for naming and translation.
///
/// A small reader of its own rather than `FolioConvert`'s extractors: `FolioConvert` depends on this
/// module (for `folio_extract`'s tables), so this module can't depend back on it.
nonisolated enum TextReader {
    /// Up to `limit` characters: a PDF's text layer (or OCR of its first pages when it has none),
    /// a rich document's text, a text file, or the text in an image. Throws for anything else.
    static func text(of url: URL, limit: Int) async throws -> String {
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        if type.conforms(to: .pdf) {
            return try await offPool { try pdfText(url, limit: limit) }
        }
        if type.conforms(to: .image) {
            return try await offPool {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
                else { throw IntelligenceError(.unsupportedInput, "\(url.lastPathComponent) isn't an image Folio can read.") }
                return String(try recognizeText(in: image).prefix(limit))
            }
        }
        if let documentType = richType(type) {
            return try await offPool {
                let string = try NSAttributedString(url: url, options: [.documentType: documentType], documentAttributes: nil)
                return String(string.string.prefix(limit))
            }
        }
        if type.conforms(to: .text) || type.conforms(to: .sourceCode) {
            return try await offPool {
                let data = try Data(contentsOf: url)
                return String(String(decoding: data.prefix(limit * 4), as: UTF8.self).prefix(limit))
            }
        }
        throw IntelligenceError(.unsupportedInput, "Folio can't read the text of \(url.lastPathComponent).")
    }

    /// The Cocoa text system's importer for rich formats. HTML is left to the plain-text path: its
    /// importer needs the main thread and WebKit.
    static func richType(_ type: UTType) -> NSAttributedString.DocumentType? {
        if type.conforms(to: .rtfd) || type.conforms(to: .flatRTFD) { return .rtfd }
        if type.conforms(to: .rtf) { return .rtf }
        switch type.preferredFilenameExtension {
        case "docx": return .officeOpenXML
        case "doc": return .docFormat
        case "odt": return .openDocument
        default: return nil
        }
    }

    private static func pdfText(_ url: URL, limit: Int) throws -> String {
        guard let document = PDFDocument(url: url), !document.isLocked else {
            throw IntelligenceError(.unsupportedInput, "\(url.lastPathComponent) is locked or isn't a PDF Folio can read.")
        }
        var text = ""
        for index in 0..<document.pageCount where text.count < limit {
            text += (document.page(at: index)?.string ?? "") + "\n"
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // A scan: read the first two pages.
            for index in 0..<min(document.pageCount, 2) {
                if let page = document.page(at: index), let image = render(page, dpi: 150) { text += try recognizeText(in: image) + "\n" }
            }
        }
        return String(text.prefix(limit))
    }

    /// A page as an opaque image at `dpi`, white behind it. Blocking; call off the cooperative pool.
    static func render(_ page: PDFPage, dpi: CGFloat) -> CGImage? {
        let box = page.bounds(for: .cropBox)
        let scale = dpi / 72
        let rotated = page.rotation % 180 != 0
        let width = Int(((rotated ? box.height : box.width) * scale).rounded())
        let height = Int(((rotated ? box.width : box.height) * scale).rounded())
        guard width > 0, height > 0, width * height < 120_000_000,
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)  // applies the crop origin and rotation itself
        return context.makeImage()
    }

    /// Accurate Vision OCR, top to bottom. Blocking; call off the cooperative pool.
    static func recognizeText(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
