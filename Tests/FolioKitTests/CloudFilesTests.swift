import AppKit
import FolioKit
import Testing

@Suite("CloudFiles")
struct CloudFilesTests {
    @Test("A file on disk or a missing path isn't a placeholder")
    func localFiles() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "cloudfiles-\(UUID().uuidString).txt")
        try Data("hi".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(!CloudFiles.isPlaceholder(file))
        #expect(!CloudFiles.isStreaming(file))
        #expect(!CloudFiles.isPlaceholder(file.appending(path: "missing")))
    }
}
