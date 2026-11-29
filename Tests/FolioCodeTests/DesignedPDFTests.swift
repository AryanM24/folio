import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import PDFKit
import Testing

@testable import FolioCode

@Suite("Designed PDF")
struct DesignedPDFTests {
    /// About four pages: headings, a table, code, a list and a quote.
    static let report: String = {
        let paragraph = String(repeating: "The quarterly review shows steady growth across regions while costs held flat. ", count: 9)
        var md = "# Quarterly Report\n\n\(paragraph)\n\n"
        for section in 1...5 {
            md += "## Section \(section)\n\n\(paragraph)\n\n\(paragraph)\n\n"
            md += "| Region | Revenue |\n|---|---:|\n| North | $1,200 |\n| South | $980 |\n\n"
            md += "```swift\nlet total = values.reduce(0, +)\n```\n\n- First\n- Second\n\n> A quote that \"matters\".\n\n"
        }
        return md
    }()

    static func document(_ output: DesignedPDF.Output) throws -> PDFDocument { try #require(PDFDocument(data: output.data)) }

    @Test func pagesTextAndMetadata() throws {
        let output = try DesignedPDF.render(markdown: Self.report)
        let pdf = try Self.document(output)
        #expect(output.pages == pdf.pageCount)
        #expect((3...6).contains(pdf.pageCount))
        let text = try #require(pdf.string)
        #expect(text.contains("Quarterly Report"))
        #expect(text.contains("Section 5"))
        #expect(text.contains("$1,200"))
        #expect(text.contains("“matters”"))  // smart quotes
        #expect(text.contains("1 of \(pdf.pageCount)"))
        #expect(pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Quarterly Report")
        #expect(pdf.documentAttributes?[PDFDocumentAttribute.creatorAttribute] as? String == "Folio")
    }

    @Test func fontsAreEmbedded() throws {
        let output = try DesignedPDF.render(markdown: Self.report)
        let raw = String(decoding: output.data, as: UTF8.self)
        // Every font dictionary carries an embedded program; none is left to the viewer.
        let fonts = raw.components(separatedBy: "/Type /FontDescriptor").count - 1
        let embedded = ["/FontFile ", "/FontFile2", "/FontFile3"].map { raw.components(separatedBy: $0).count - 1 }.reduce(0, +)
        #expect(fonts >= 3)
        #expect(embedded == fonts)
    }

    @Test func headingsAreNeverLastOnAPage() throws {
        // Enough filler that some heading would land at a page's foot without keep-with-next.
        for filler in stride(from: 30, through: 46, by: 2) {
            let md = (1...6).map { "## Heading \($0)\n\n" + String(repeating: "Line of text. ", count: filler * 4) }.joined(
                separator: "\n\n")
            let pdf = try Self.document(try DesignedPDF.render(markdown: md))
            for index in 0..<pdf.pageCount {
                let lines = (pdf.page(at: index)?.string ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                let body = lines.filter { !$0.isEmpty && !$0.hasSuffix(" of \(pdf.pageCount)") }
                #expect(!(body.last ?? "").hasPrefix("Heading"), "filler \(filler), page \(index + 1)")
            }
        }
    }

    @Test(arguments: DesignedPDF.Theme.allCases)
    func everyThemeRenders(_ theme: DesignedPDF.Theme) throws {
        var options = DesignedPDF.Options()
        options.theme = theme
        options.cover = theme == .report
        options.author = "Ada Lovelace"
        let output = try DesignedPDF.render(markdown: Self.report, options: options)
        let pdf = try Self.document(output)
        #expect(pdf.pageCount == output.pages)
        #expect(pdf.string?.contains("Section 3") == true)
        if theme == .report { #expect(pdf.page(at: 0)?.string?.contains("Ada Lovelace") == true) }  // the cover
    }

    @Test func frontMatterAndFigures() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "designed-pdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = NSImage(size: NSSize(width: 200, height: 100), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try png.write(to: folder.appending(path: "chart.png"))

        var options = DesignedPDF.Options()
        options.baseURL = folder
        let md =
            "---\ntitle: Memo title\ntheme: memo\nto: Everyone\n---\n\nBody.\n\n![A small chart](chart.png)\n\n![Remote](https://example.com/x.png)\n"
        let output = try DesignedPDF.render(markdown: md, options: options)
        let text = try #require(try Self.document(output).string)
        #expect(text.contains("Memo title"))
        #expect(text.contains("Everyone"))
        #expect(text.contains("A small chart"))  // the caption
        #expect(output.warnings.count == 1)  // the remote image, never fetched
        #expect(output.warnings.first?.contains("example.com") == true)

        options.allowImage = { _ in false }
        #expect(try DesignedPDF.render(markdown: md, options: options).warnings.count == 2)
    }

    @Test func smartPunctuation() {
        let builder = Builder(style: Style(.report), options: .init(), fields: [], paper: .letter)
        #expect(builder.smart("\"Hi\" -- it's 'fine'... a - b") == "“Hi” — it’s ‘fine’… a – b")
    }

    /// The speed budget, loosely: a typical report in well under a second even on a busy CI
    /// machine (it takes tens of milliseconds on an M-series Mac).
    @Test func fastEnoughForAgents() throws {
        DesignedPDF.warmUp()
        let start = ContinuousClock.now
        let output = try DesignedPDF.render(markdown: Self.report)
        let elapsed = ContinuousClock.now - start
        #expect(output.pages >= 3)
        #expect(elapsed < .seconds(1), "took \(elapsed)")
    }
}
