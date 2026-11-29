import AppKit
import PDFKit
import Testing

@testable import FolioPDF

@Suite("Extract pages and remove blank pages")
struct PageToolTests {
    @Test(
        "Page lists people type",
        arguments: [
            ("1", [0]), ("1-3", [0, 1, 2]), ("2, 4", [1, 3]), (" 3-1 ", [2, 1, 0]), ("1-2,5", [0, 1, 4]),
        ])
    func parsesRanges(_ text: String, _ pages: [Int]) {
        #expect(PageRanges.parse(text, pageCount: 5) == pages)
    }

    @Test(arguments: ["", "0", "6", "1-9", "a", "1--2", "2-", ","])
    func rejectsBadRanges(_ text: String) {
        #expect(PageRanges.parse(text, pageCount: 5) == nil)
    }

    private func save(_ document: PDFDocument) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "FolioPageTools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "Report.pdf")
        try #require(document.write(to: url))
        return url
    }

    @Test func extractsPagesInOrder() throws {
        let input = try save(Fixtures.document(pages: 5))
        let output = try PDFToolJobs.extractPages(input, ranges: "4, 1-2")
        #expect(output.lastPathComponent == "Report pages 4,1-2.pdf")
        let result = try #require(PDFDocument(url: output))
        #expect(result.pageCount == 3)
        #expect(result.page(at: 0)?.string?.contains("Page 4") == true)
        #expect(result.page(at: 2)?.string?.contains("Page 2") == true)
    }

    @Test func removesOnlyBlankPages() throws {
        let document = Fixtures.document(pages: 3)
        let blank = try #require(PageFactory.render(mediaBox: PageFactory.letter) { _ in })
        document.insert(blank, at: 1)
        #expect(PDFOperations.isBlank(blank))
        #expect(!PDFOperations.isBlank(try #require(document.page(at: 0))))
        let input = try save(document)
        let outputs = try PDFToolJobs.removeBlankPages([input])
        let output = try #require(outputs.first)
        let result = try #require(PDFDocument(url: output))
        #expect(result.pageCount == 3)
        #expect(result.page(at: 1)?.string?.contains("Page 2") == true)
    }

    @Test func saysSoWhenThereAreNoBlankPages() throws {
        let input = try save(Fixtures.document(pages: 2))
        #expect(throws: (any Error).self) { try PDFToolJobs.removeBlankPages([input]) }
    }
}
