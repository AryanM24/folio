import FolioKit
import PDFKit
import Testing

@testable import FolioPDF

@Suite(.timeLimit(.minutes(2))) struct CompareTests {
    @Test func identicalDocumentsHaveNoChanges() {
        let result = PDFComparer.compare(Fixtures.document(pages: 2), Fixtures.document(pages: 2))
        #expect(result.identical)
        #expect(result.text.isEmpty && result.pages.isEmpty)
    }

    @Test func wordChangesAreFoundOnTheirPages() throws {
        let original = Fixtures.document(pages: 2, extra: [1: "The fee is ten dollars"])
        let revision = Fixtures.document(pages: 2, extra: [1: "The fee is twenty dollars monthly"])
        let result = PDFComparer.compare(original, revision)
        #expect(!result.identical)
        // "monthly" is a second run of added words.
        #expect(result.text.map(\.kind) == [.removed, .added, .added])
        #expect(result.text.map(\.text) == ["ten", "twenty", "monthly"])
        #expect(result.text.allSatisfy { $0.page == 2 })
        // Page 1 is pixel-identical; page 2 changed around the edited line (drawn at y = 400).
        #expect(result.pages.map(\.page) == [2])
        let box = try #require(result.pages[0].box)
        #expect(box[1] < 420 && box[1] + box[3] > 395)
    }

    @Test func visualOnlyChangeIsFound() throws {
        let original = Fixtures.document(pages: 1)
        let revision = Fixtures.document(pages: 1)
        let page = try #require(revision.page(at: 0))
        let square = PDFAnnotation(bounds: CGRect(x: 300, y: 100, width: 80, height: 80), forType: .square, withProperties: nil)
        square.color = .red
        page.addAnnotation(square)
        let result = PDFComparer.compare(original, revision)
        #expect(result.text.isEmpty)
        #expect(result.pages.count == 1)
        #expect(result.pages[0].changed > 0)
    }

    @Test func extraPagesAreReported() {
        let result = PDFComparer.compare(Fixtures.document(pages: 1), Fixtures.document(pages: 2))
        #expect(result.pages.contains { $0.page == 2 && $0.onlyIn == "revision" })
        #expect(result.json.contains("\"only_in\":\"revision\""))
    }

    @Test func insertedAndRemovedPagesDontShiftTheRest() throws {
        let texts = [0: "alpha bravo charlie", 1: "delta echo foxtrot", 2: "golf hotel india", 3: "juliet kilo lima"]
        let original = Fixtures.document(pages: 4, extra: texts)
        // The revision drops page 2 and inserts a new page before the last one.
        let bytes = try #require(original.dataRepresentation())
        let revision = try #require(PDFDocument(data: bytes))
        revision.removePage(at: 1)
        let inserted = try #require(Fixtures.document(pages: 1, extra: [0: "mike november oscar papa"]).page(at: 0))
        revision.insert(inserted, at: 2)
        let pages = PDFComparer.compare(original, revision).pages
        #expect(pages.map(\.id) == ["original:2", "revision:3"])
        #expect(pages.allSatisfy { $0.changed == 1 })
    }

    @Test func toolReportIsJSONAndChangesPDFIsMarkedUp() throws {
        let folder = try Fixtures.temporaryFolder()
        let a = try Fixtures.write(Fixtures.document(pages: 1, extra: [0: "alpha beta"]), to: folder, name: "v1")
        let b = try Fixtures.write(Fixtures.document(pages: 1, extra: [0: "alpha gamma"]), to: folder, name: "v2")
        let json = try PDFToolJobs.comparison([a, b]).result.json
        #expect(json.contains("\"text\":\"gamma\""))
        #expect(json.contains("\"kind\":\"removed\""))
        let marked = try PDFOperations.load(try PDFToolJobs.changesPDF([a, b]))
        let annotations = marked.page(at: 0)?.annotations ?? []
        #expect(annotations.contains { $0.type == "Highlight" })
        #expect(annotations.contains { $0.contents?.contains("Removed: beta") == true })
        #expect(throws: FolioError.self) { try PDFToolJobs.comparison([a]) }
    }
}
