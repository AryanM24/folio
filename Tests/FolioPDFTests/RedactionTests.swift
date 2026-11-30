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

    @Test func repeatedShortTextElsewhereOnThePageStillSaves() throws {
        let original = Fixtures.document(pages: 1, extra: [0: "Ref 42 and 42"])
        let originalText = try #require(original.page(at: 0)?.string)
        // Redact only the first "42"; the output keeps the second one.
        let first = try #require(try RedactionFinder.find(in: original, kinds: [], regex: "42").first)
        let output = Fixtures.document(pages: 1, extra: [0: "Ref XX and 42"])
        try RedactionFinder.verify(output, removed: [first], original: [0: originalText])
    }

    @Test func survivingTextIsRefusedEvenWhenTheBoxReadsEmpty() throws {
        let originalText = try #require(Self.sample.page(at: 0)?.string)
        // The box sits over blank paper, so selection by area finds nothing, but the text survives.
        let match = RedactionFinder.Match(
            page: 0, kind: .email, text: "alice@example.com", location: 0, length: 17,
            rects: [CGRect(x: 300, y: 100, width: 60, height: 20)])
        #expect(throws: FolioError.self) { try RedactionFinder.verify(Self.sample, removed: [match], original: [0: originalText]) }
        // A missing page or missing original text fails closed too.
        let elsewhere = RedactionFinder.Match(page: 5, kind: .email, text: "x", location: 0, length: 1, rects: [])
        #expect(throws: FolioError.self) { try RedactionFinder.verify(Self.sample, removed: [elsewhere], original: [5: "x"]) }
        #expect(throws: FolioError.self) { try RedactionFinder.verify(Self.sample, removed: [match], original: [:]) }
    }

    @Test func scrubDropsMatchedTextFromTitleAndBookmarks() throws {
        let document = Fixtures.document(pages: 1, extra: [0: "Write to alice@example.com today"])
        let matches = try RedactionFinder.find(in: document, kinds: [.email])
        document.documentAttributes = [
            PDFDocumentAttribute.titleAttribute: "Letter to Alice@Example.com", PDFDocumentAttribute.authorAttribute: "Bob",
        ]
        let root = PDFOutline()
        let leaky = PDFOutline(), fine = PDFOutline()
        leaky.label = "alice@example.com"
        fine.label = "Intro"
        root.insertChild(leaky, at: 0)
        root.insertChild(fine, at: 1)
        document.outlineRoot = root

        RedactionFinder.scrubMetadata(document, matches: matches)
        #expect(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] == nil)
        #expect(document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == "Bob")
        #expect(document.outlineRoot?.numberOfChildren == 1)
        #expect(document.outlineRoot?.child(at: 0)?.label == "Intro")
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
