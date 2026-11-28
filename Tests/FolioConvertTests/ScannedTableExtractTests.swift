import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioIntelligence
import PDFKit
import Testing

@testable import FolioConvert

/// `folio_extract` on a scan: Markdown tables on macOS 26, plain OCR before.
@Suite("Scanned tables", .timeLimit(.minutes(2)))
struct ScannedTableExtractTests {
    /// A one-page PDF that is only a picture of a ruled table: no text layer.
    static func scannedPDF(in folder: URL) throws -> URL {
        let rows = [["City", "Population"], ["Lisbon", "545000"], ["Porto", "232000"]]
        let size = NSSize(width: 1100, height: 600)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.white.setFill()
            NSRect(origin: .zero, size: size).fill()
            NSColor.black.setStroke()
            for (r, row) in rows.enumerated() {
                for (c, text) in row.enumerated() {
                    let rect = NSRect(x: 80 + c * 460, y: 420 - r * 110, width: 460, height: 110)
                    NSBezierPath(rect: rect).stroke()
                    NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 44)])
                        .draw(at: NSPoint(x: rect.minX + 20, y: rect.minY + 30))
                }
            }
            return true
        }
        let document = PDFDocument()
        document.insert(PDFPage(image: image)!, at: 0)
        let url = folder.appending(path: "scan.pdf")
        #expect(document.write(to: url))
        return url
    }

    @Test(.enabled(if: DocumentTables.isAvailable, "needs macOS 26"))
    func scannedPDFsGetMarkdownTables() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try Self.scannedPDF(in: folder)
        let markdown = try await Engine.extract(url, as: .markdown)
        #expect(markdown.contains("| --- | --- |"))
        #expect(markdown.contains("Lisbon") && markdown.contains("232000"))
        let text = try await Engine.extract(url, as: .text)
        #expect(text.contains("Porto") && !text.contains("| --- |"))
    }

    @Test func intelligenceErrorsKeepTheirCodeAndHint() {
        let error = Engine.wrap(IntelligenceError(.languageNotInstalled, "French isn't downloaded.", hint: "Download it in Settings."))
        #expect(error.code == .languageNotInstalled && error.code.rawValue == "LANGUAGE_NOT_INSTALLED")
        #expect(error.hint == "Download it in Settings.")
        #expect(Engine.wrap(IntelligenceError(.unavailable, "Needs macOS 26.")).code.rawValue == "UNAVAILABLE")
    }
}
