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

    @Test func unlockAsksForASeparateOwnerPassword() throws {
        let folder = try Fixtures.temporaryFolder()
        let input = folder.appending(path: "restricted.pdf")
        try PDFSecurity.protectedData(Fixtures.document(pages: 2), password: "open", ownerPassword: "boss", permissions: .print)
            .write(to: input)
        #expect(throws: PDFSecurity.OwnerPasswordNeeded.self) { try PDFToolJobs.unlock(input, password: "open") }
        #expect(throws: PDFSecurity.OwnerPasswordNeeded.self) { try PDFToolJobs.unlock(input, password: "open", owner: "nope") }
        for (password, owner) in [("open", "boss"), ("", "boss")] {
            let plain = try PDFOperations.load(try PDFToolJobs.unlock(input, password: password, owner: owner))
            #expect(!plain.isEncrypted && plain.pageCount == 2)
        }
    }

    @Test func unlockLiftsRestrictionsWithNoOpenPassword() throws {
        let folder = try Fixtures.temporaryFolder()
        let input = folder.appending(path: "no-copy.pdf")
        try PDFOperations.data(
            Fixtures.document(pages: 1),
            options: [.userPasswordOption: "", .ownerPasswordOption: "boss", .accessPermissionsOption: PDFSecurity.Permissions.view.raw]
        ).write(to: input)
        #expect(throws: PDFSecurity.OwnerPasswordNeeded.self) { try PDFToolJobs.unlock(input, password: nil) }
        #expect(!(try PDFOperations.load(try PDFToolJobs.unlock(input, password: nil, owner: "boss"))).isEncrypted)
    }

    @Test func unlockKeepsTheOutline() throws {
        let folder = try Fixtures.temporaryFolder()
        let outlined = try #require(Fixtures.outlined(["Intro": 0, "End": 2]))
        let input = folder.appending(path: "book.pdf")
        try PDFSecurity.protectedData(outlined, password: "pw").write(to: input)
        let plain = try PDFOperations.load(try PDFToolJobs.unlock(input, password: "pw"))
        let root = try #require(plain.outlineRoot)
        #expect(root.numberOfChildren == 2)
        #expect(root.child(at: 1)?.label == "End")
        #expect(root.child(at: 1)?.destination?.page.map { plain.index(for: $0) } == 2)
    }
}
