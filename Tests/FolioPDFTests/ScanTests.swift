import AppKit
import FolioKit
import PDFKit
import Testing

@testable import FolioPDF

@Suite(.timeLimit(.minutes(3))) struct ScanTests {
    /// A "photo": white paper on a dark desk, with `lines` printed on it, turned by
    /// `quarterTurns` × 90° counter-clockwise (so 1 is a sideways scan).
    static func photo(_ lines: [String], quarterTurns: Int = 0, width: Int = 1400, height: Int = 1800) -> CGImage? {
        let turned = quarterTurns % 2 == 1
        let (w, h) = turned ? (height, width) : (width, height)
        guard
            let context = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 0.15, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Rotate the drawing so the paper and its text turn together.
        context.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        context.rotate(by: CGFloat(quarterTurns) * .pi / 2)
        context.translateBy(x: -CGFloat(width) / 2, y: -CGFloat(height) / 2)
        context.setFillColor(.white)
        context.fill(CGRect(x: 150, y: 150, width: width - 300, height: height - 300))
        for (index, line) in lines.enumerated() {
            let ct = CTLineCreateWithAttributedString(
                NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 64), .foregroundColor: NSColor.black]))
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: 250, y: CGFloat(height) - 400 - CGFloat(index) * 120)
            CTLineDraw(ct, context)
        }
        return context.makeImage()
    }

    static func save(_ image: CGImage, in folder: URL, name: String) throws -> URL {
        let url = folder.appending(path: "\(name).png")
        try #require(Rasterizer.encode(image, as: .png)).write(to: url)
        return url
    }

    @Test func photoBecomesAFlatSearchablePage() async throws {
        let image = try #require(Self.photo(["Invoice 4471", "Total due 98 dollars"]))
        let page = try await Scanner.page(from: image, filter: .grayscale)
        let text = page.string ?? ""
        #expect(text.contains("Invoice"))
        #expect(text.contains("98"))
        // The page is the paper, not the desk: no dark border survives the crop.
        let corner = try #require(Fixtures.color(of: page, at: CGPoint(x: 3, y: 3)))
        #expect(corner.red > 0.7)
        let media = page.bounds(for: .mediaBox)
        #expect(media.height > media.width)
    }

    @Test(arguments: [(0, CGImagePropertyOrientation.up), (1, .right), (2, .down), (3, .left)])
    func orientationIsDetected(turns: Int, expected: CGImagePropertyOrientation) async throws {
        let image = try #require(Self.photo(["Sideways receipt", "Paid in full"], quarterTurns: turns))
        let (lines, orientation) = try await TextRecognizer.recognizeAnyOrientation(image)
        #expect(orientation == expected)
        // In the upright frame the first line is above the second and wider than tall.
        let first = try #require(lines.first { $0.text.contains("Sideways") })
        let second = try #require(lines.first { $0.text.contains("Paid") })
        #expect(first.box.midY > second.box.midY)
        #expect(first.box.width > first.box.height)
    }

    @Test func sidewaysPhotoComesOutUpright() async throws {
        let image = try #require(Self.photo(["Sideways receipt", "Paid in full"], quarterTurns: 1))
        let page = try await Scanner.page(from: image, filter: .color)
        #expect(page.string?.contains("Sideways receipt") == true)
        let media = page.bounds(for: .mediaBox)
        #expect(media.height > media.width)
        // The first line is near the top of the upright page.
        let text = try #require(page.string as NSString?)
        let bounds = try #require(page.selection(for: text.range(of: "Sideways"))).bounds(for: page)
        #expect(bounds.midY > media.height * 0.6)
    }

    @Test func toolMakesOnePDFFromSeveralImages() async throws {
        let folder = try Fixtures.temporaryFolder()
        let a = try Self.save(try #require(Self.photo(["First page here"])), in: folder, name: "a")
        let b = try Self.save(try #require(Self.photo(["Second page here"], quarterTurns: 2)), in: folder, name: "b")
        let output = try await PDFToolJobs.scan([a, b], filter: .bw)
        #expect(output.lastPathComponent == "Scan.pdf")
        let document = try PDFOperations.load(output)
        #expect(document.pageCount == 2)
        #expect(document.page(at: 0)?.string?.contains("First") == true)
        #expect(document.page(at: 1)?.string?.contains("Second") == true)
    }

    /// The editor's Recognize Text no longer assumes upright scans.
    @Test func recognizeTextHandlesASidewaysScan() async throws {
        let image = try #require(Self.photo(["Rotated contract text"], quarterTurns: 3, width: 1600, height: 1000))
        let media = CGRect(x: 0, y: 0, width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2)
        let page = try #require(PageFactory.render(mediaBox: media) { $0.draw(image, in: media) })
        let document = PDFDocument()
        document.insert(page, at: 0)
        let model = PDFEditorModel(document: PDFFileDocument(pdf: document))
        await model.recognizeTextOnAllPages()
        let rebuilt = try #require(document.page(at: 0))
        let text = try #require(rebuilt.string as NSString?)
        #expect(text.range(of: "contract").location != NSNotFound)
        // The selectable word sits over the printed one: a tall, narrow box (the text runs vertically).
        let range = text.range(of: "contract")
        if range.location != NSNotFound {
            let bounds = try #require(rebuilt.selection(for: range)).bounds(for: rebuilt)
            #expect(bounds.height > bounds.width)
        }
    }
}
