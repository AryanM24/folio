import FolioKit
import PDFKit
import Testing

@testable import FolioPDF

@Suite struct SecurityTests {
    @Test func protectedCopyReopensOnlyWithItsPassword() throws {
        let data = try PDFSecurity.protectedData(Fixtures.document(pages: 2), password: "open sesame", permissions: .view)
        let reopened = try #require(PDFDocument(data: data))
        #expect(reopened.isLocked)
        #expect(!reopened.unlock(withPassword: "nope"))
        #expect(reopened.unlock(withPassword: "open sesame"))
        #expect(reopened.pageCount == 2)
        #expect(!reopened.allowsPrinting && !reopened.allowsCopying)
    }

    @Test func emptyPasswordIsRefused() {
        #expect(throws: FolioError.self) { try PDFSecurity.protectedData(Fixtures.document(pages: 1), password: "") }
    }

    @Test func unlockToolWritesAnUnencryptedCopy() throws {
        let folder = try Fixtures.temporaryFolder()
        let data = try PDFSecurity.protectedData(Fixtures.document(pages: 3, extra: [2: "last"]), password: "pw")
        let input = folder.appending(path: "locked.pdf")
        try data.write(to: input)
        #expect(throws: FolioError.self) { try PDFToolJobs.unlock(input, password: "bad") }
        let output = try PDFToolJobs.unlock(input, password: "pw")
        #expect(output.lastPathComponent == "locked unlocked.pdf")
        let plain = try PDFOperations.load(output)
        #expect(!plain.isEncrypted)
        #expect(plain.pageCount == 3)
        #expect(plain.page(at: 2)?.string?.contains("last") == true)
        // The input is untouched and still protected.
        #expect(PDFDocument(url: input)?.isLocked == true)
    }

    @Test func protectToolVerifiesItsOutput() throws {
        let folder = try Fixtures.temporaryFolder()
        let input = try Fixtures.write(Fixtures.document(pages: 1), to: folder, name: "memo")
        let output = try PDFToolJobs.protect(input, password: "pw", owner: "owner", permissions: .print)
        let document = try #require(PDFDocument(url: output))
        #expect(document.unlock(withPassword: "pw"))
        #expect(document.permissionsStatus == .user)
        let asOwner = try #require(PDFDocument(url: output))
        #expect(asOwner.unlock(withPassword: "owner"))
        #expect(asOwner.permissionsStatus == .owner)
    }

    @Test func lockedFilesOpenInTheEditor() throws {
        let data = try PDFSecurity.protectedData(Fixtures.document(pages: 1), password: "pw")
        let locked = try #require(PDFDocument(data: data))
        let model = PDFEditorModel(document: PDFFileDocument(pdf: locked))
        #expect(model.isLocked)
        #expect(!model.unlock(with: "wrong"))
        #expect(model.unlock(with: "pw"))
        #expect(!model.isLocked)
        #expect(model.isProtected)
    }
}
