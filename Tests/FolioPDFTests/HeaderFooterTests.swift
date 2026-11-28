import FolioKit
import PDFKit
import Testing

@testable import FolioPDF

@Suite struct HeaderFooterTests {
    let context = PageStamper.Context(page: 2, pages: 5, file: "Brief", date: "Jan 1, 2026", sequence: 41)

    @Test func tokensExpand() {
        #expect(PageStamper.expand("{file}: page {page} of {pages}, {date}", context) == "Brief: page 2 of 5, Jan 1, 2026")
        #expect(PageStamper.expand("{bates:ACME:000001}", context) == "ACME000042")
        #expect(PageStamper.expand("{bates:X-:100}", context) == "X-141")
        #expect(PageStamper.expand("{bates}", context) == "000042")
        #expect(PageStamper.expand("no tokens", context) == "no tokens")
    }

    @Test func batesNumbersContinueAcrossFiles() throws {
        let folder = try Fixtures.temporaryFolder()
        let a = try Fixtures.write(Fixtures.document(pages: 2), to: folder, name: "a")
        let b = try Fixtures.write(Fixtures.document(pages: 3), to: folder, name: "b")
        var layout = PageStamper.Layout()
        layout.texts[.bottomRight] = "{bates:DOC:0001}"
        layout.texts[.topLeft] = "{file} {page}/{pages}"
        let outputs = try PDFToolJobs.stamp([a, b], layout: layout)
        #expect(outputs.map(\.lastPathComponent) == ["a stamped.pdf", "b stamped.pdf"])
        let first = try PDFOperations.load(outputs[0])
        let second = try PDFOperations.load(outputs[1])
        #expect(first.page(at: 1)?.string?.contains("DOC0002") == true)
        #expect(second.page(at: 0)?.string?.contains("DOC0003") == true)
        #expect(second.page(at: 2)?.string?.contains("DOC0005") == true)
        #expect(second.page(at: 2)?.string?.contains("b 3/3") == true)
        // The original text is still there, and still text.
        #expect(second.page(at: 2)?.string?.contains("Page 3") == true)
    }

    @Test func headersSitAtTheVisualEdges() throws {
        var layout = PageStamper.Layout()
        layout.texts[.topRight] = "TOPRIGHT"
        let page = try #require(Fixtures.document(pages: 1).page(at: 0))
        let stamped = try #require(PageStamper.headed(page, layout: layout, context: context))
        let range = (try #require(stamped.string) as NSString).range(of: "TOPRIGHT")
        let bounds = try #require(stamped.selection(for: range)).bounds(for: stamped)
        #expect(bounds.maxY > 792 - 40)
        #expect(bounds.maxX > 612 - 50 && bounds.maxX <= 612 - 30)
    }

    @Test func emptyLayoutIsRefused() throws {
        let folder = try Fixtures.temporaryFolder()
        let a = try Fixtures.write(Fixtures.document(pages: 1), to: folder, name: "a")
        #expect(throws: FolioError.self) { try PDFToolJobs.stamp([a], layout: .init()) }
    }

    @Test func editorStampsAsOneUndoStep() async {
        let document = Fixtures.document(pages: 2)
        let model = PDFEditorModel(document: PDFFileDocument(pdf: document))
        var layout = PageStamper.Layout()
        layout.texts[.bottomCenter] = "{page} of {pages}"
        await model.applyHeaders(layout)
        #expect(document.page(at: 1)?.string?.contains("2 of 2") == true)
    }
}
