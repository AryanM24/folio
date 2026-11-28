import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import Testing

@testable import FolioIntelligence

@Suite("Summaries and names")
struct SummarizerTests {
    @Test func chunksKeepParagraphsAndRespectTheSize() {
        let paragraph = String(repeating: "word ", count: 300)  // 1,500 characters
        let text = Array(repeating: paragraph, count: 10).joined(separator: "\n")
        let chunks = Chunker.chunks(text, size: 4000)
        #expect(chunks.count == 5)
        #expect(chunks.allSatisfy { $0.count <= 4000 })
        #expect(chunks.joined(separator: " ").split(separator: " ").count == 3000)
    }

    @Test func aLongParagraphIsCutAtAWord() {
        let text = String(repeating: "abcdefghi ", count: 100)  // 1,000 characters, no newline
        let chunks = Chunker.chunks(text, size: 95)
        #expect(chunks.allSatisfy { $0.count <= 95 })
        #expect(chunks.allSatisfy { !$0.hasPrefix(" ") && $0.split(separator: " ").allSatisfy { $0 == "abcdefghi" } })
        #expect(Chunker.chunks("  \n\n ").isEmpty)
    }

    @Test func factsMergeWithoutDuplicates() {
        #expect(Summarizer.merge([["Acme Corp", "Jane Doe"], ["acme corp", " ", "Bob"]]) == ["Acme Corp", "Jane Doe", "Bob"])
        #expect(Summarizer.merge([Array(repeating: "x", count: 1) + (1...20).map(String.init)], limit: 3) == ["x", "1", "2"])
    }

    @Test func suggestedNamesBecomeFinderNames() {
        #expect(SmartNames.sanitize("acme_corp_invoice_march_2025", extension: "pdf") == "acme corp invoice march 2025")
        #expect(SmartNames.sanitize("\"Q3 report: final.pdf\"", extension: "pdf") == "Q3 report final")
        #expect(SmartNames.sanitize("a/b\\c\n d", extension: "") == "abc d")
        #expect(SmartNames.sanitize(" ... ", extension: "txt") == nil)
        #expect(SmartNames.sanitize(String(repeating: "long ", count: 40), extension: "")!.count <= 80)
    }

    @Test(.enabled(if: Intelligence.isLanguageModelAvailable, "needs macOS 26 with Apple Intelligence"), .timeLimit(.minutes(3)))
    func summarizesWithTheOnDeviceModel() async throws {
        let text = """
            Consulting agreement between Acme Corp and Jane Doe, signed March 3, 2025.
            Jane Doe will review Acme's warehouse software and deliver a written report by April 30, 2025.
            Acme pays $4,500 on signing and $4,500 on delivery of the report.
            """
        let summary = try await Summarizer.summarize(text)
        #expect(!summary.summary.isEmpty)
        #expect(!summary.isPartial)
        #expect(summary.parties.contains { $0.localizedCaseInsensitiveContains("Acme") })
        let answer = try await Summarizer.ask("When is the report due?", about: text)
        #expect(answer.contains("30") || answer.localizedCaseInsensitiveContains("april"))
    }

    @Test(.enabled(if: Intelligence.isLanguageModelAvailable, "needs macOS 26 with Apple Intelligence"), .timeLimit(.minutes(3)))
    func suggestsNamesFromContent() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "scan0001.txt")
        try Data("INVOICE\nAcme Corp\nInvoice number 1042\nDate: 2025-03-03\nConsulting services: $450.00\n".utf8).write(to: file)
        let unreadable = folder.appending(path: "blob.bin")
        try Data([0, 1, 2]).write(to: unreadable)
        let names = try await SmartNames.suggestNames(for: [file, unreadable])
        #expect(names[unreadable] == nil)
        let name = try #require(names[file])
        #expect(!name.contains("/") && !name.hasSuffix(".txt") && name.count <= 80)
        #expect(name.localizedCaseInsensitiveContains("acme") || name.localizedCaseInsensitiveContains("invoice"))
    }

    @Test(.enabled(if: !Intelligence.isLanguageModelAvailable)) func saysWhyWhenUnavailable() async {
        await #expect(throws: IntelligenceError.self) { try await Summarizer.summarize("Some text.") }
        #expect(Intelligence.languageModelUnavailableReason != nil)
    }
}
