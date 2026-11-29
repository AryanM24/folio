import FolioKit
import PDFKit
import Testing

@testable import FolioPDF

@Suite(.timeLimit(.minutes(2))) struct RedactionTests {
    static let sample = Fixtures.document(
        pages: 2, extra: [0: "Write to alice@example.com today", 1: "Call 555-123-4567 or SSN 123-45-6789"])

    @Test func findsEachKindOnItsPage() throws {
        let matches = try RedactionFinder.find(in: Self.sample, kinds: [.email, .phone, .ssn])
        #expect(matches.map(\.kind) == [.email, .phone, .ssn])
        #expect(matches.map(\.page) == [0, 1, 1])
        #expect(matches[0].text == "alice@example.com")
        #expect(matches[2].text == "123-45-6789")
        // Boxes sit over the words: the fixture draws its extra line at y = 400.
        #expect(matches.allSatisfy { $0.rects.allSatisfy { $0.minY < 420 && $0.maxY > 395 } })
    }

    @Test func customRegexAndBadInput() throws {
        let matches = try RedactionFinder.find(in: Self.sample, kinds: [], regex: "alice")
        #expect(matches.count == 1)
        #expect(matches[0].kind == .custom)
        #expect(throws: FolioError.self) { try RedactionFinder.find(in: Self.sample, kinds: [], regex: "(") }
        #expect(throws: FolioError.self) { try RedactionFinder.kinds("email, ssn, horoscope") }
        #expect(try RedactionFinder.kinds(" Email,phone ") == [.email, .phone])
    }

    @Test func reportListsMatchesWithoutChangingAnything() throws {
        let matches = try RedactionFinder.find(in: Self.sample, kinds: [.email])
        let report = RedactionFinder.report(matches, file: "/x.pdf")
        #expect(report.contains("\"count\":1"))
        #expect(report.contains("alice@example.com"))
        #expect(Self.sample.page(at: 0)?.string?.contains("alice@example.com") == true)
    }

    @Test func toolRemovesTheTextAndKeepsTheRestSearchable() async throws {
        let folder = try Fixtures.temporaryFolder()
        let input = try Fixtures.write(Self.sample, to: folder, name: "letter")
        let output = try await PDFToolJobs.redact(input, kinds: [.email, .ssn], regex: nil, searchable: true)
        #expect(output.lastPathComponent == "letter redacted.pdf")
        let redacted = try PDFOperations.load(output)
        let first = redacted.page(at: 0)?.string ?? ""
        let second = redacted.page(at: 1)?.string ?? ""
        #expect(!first.contains("alice"))
        #expect(!second.contains("123-45-6789"))
        // OCR brings back the words that weren't redacted.
        #expect(first.contains("Page 1"))
        #expect(second.contains("555"))
        // The input still has everything.
        #expect(try PDFOperations.load(input).page(at: 0)?.string?.contains("alice@example.com") == true)
    }

    @Test func verifyChecksTheRedactedAreaNotTheWholePage() throws {
        let matches = try RedactionFinder.find(in: Self.sample, kinds: [.email])
        // Unredacted, the text under the box is still there.
        #expect(throws: FolioError.self) { try RedactionFinder.verify(Self.sample, removed: matches) }
        // The same word elsewhere on the page doesn't count: only what's inside the box does.
        let elsewhere = RedactionFinder.Match(
            page: 0, kind: .custom, text: "Page", location: 0, length: 4, rects: [CGRect(x: 300, y: 100, width: 60, height: 20)])
        try RedactionFinder.verify(Self.sample, removed: [elsewhere])
    }

    @Test func toolRefusesWhenNothingMatches() async throws {
        let folder = try Fixtures.temporaryFolder()
        let input = try Fixtures.write(Fixtures.document(pages: 1), to: folder, name: "plain")
        await #expect(throws: FolioError.self) { try await PDFToolJobs.redact(input, kinds: [.email], regex: nil, searchable: false) }
    }

    @Test func editorRedactsReviewedMatchesAsOneUndoStep() async throws {
        let document = Fixtures.document(pages: 2, extra: [0: "Write to alice@example.com today"])
        let model = PDFEditorModel(document: PDFFileDocument(pdf: document))
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let matches = try await model.findRedactions(kinds: [.email], regex: "")
        #expect(matches.count == 1)
        undo.beginUndoGrouping()
        await model.applyRedactions(matches)
        undo.endUndoGrouping()
        #expect(document.page(at: 0)?.string?.contains("alice") != true)
        #expect(document.page(at: 1)?.string?.contains("Page 2") == true)
        undo.undo()
        #expect(document.page(at: 0)?.string?.contains("alice@example.com") == true)
    }
}
