import AppKit
import FolioKit
import Testing

@Suite("GoogleDrive")
struct GoogleDriveTests {
    private func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "gdrive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Finds My Drive and Shared drives for each account, naming accounts only when there are several")
    func folders() throws {
        let storage = try temp()
        defer { try? FileManager.default.removeItem(at: storage) }
        #expect(GoogleDrive.folders(in: storage).isEmpty)
        try FileManager.default.createDirectory(
            at: storage.appending(path: "GoogleDrive-a@x.com/My Drive"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: storage.appending(path: "OneDrive-Personal"), withIntermediateDirectories: true)
        #expect(GoogleDrive.folders(in: storage).map(\.name) == ["My Drive"])
        try FileManager.default.createDirectory(
            at: storage.appending(path: "GoogleDrive-b@x.com/My Drive"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: storage.appending(path: "GoogleDrive-b@x.com/Shared drives"), withIntermediateDirectories: true)
        #expect(
            GoogleDrive.folders(in: storage).map(\.name) == ["My Drive (a@x.com)", "My Drive (b@x.com)", "Shared drives (b@x.com)"])
    }

    @Test("Shortcuts open their Google page; anything odd is refused")
    func shortcuts() throws {
        let folder = try temp()
        defer { try? FileManager.default.removeItem(at: folder) }
        func shortcut(_ name: String, _ json: String) throws -> URL {
            let url = folder.appending(path: name)
            try Data(json.utf8).write(to: url)
            return url
        }
        let doc = try shortcut("Plan.gdoc", #"{"doc_id":"1AbC-d_9","email":"a@x.com"}"#)
        #expect(GoogleDrive.webURL(forShortcut: doc)?.absoluteString == "https://docs.google.com/document/d/1AbC-d_9/edit")
        let sheet = try shortcut("Budget.gsheet", #"{"url":"https://docs.google.com/spreadsheets/d/xyz/edit"}"#)
        #expect(GoogleDrive.webURL(forShortcut: sheet)?.absoluteString == "https://docs.google.com/spreadsheets/d/xyz/edit")
        #expect(GoogleDrive.webURL(forShortcut: try shortcut("Evil.gdoc", #"{"url":"https://evil.example/x"}"#)) == nil)
        #expect(GoogleDrive.webURL(forShortcut: try shortcut("Look.gdoc", #"{"url":"https://evilgoogle.com/x"}"#)) == nil)
        #expect(GoogleDrive.webURL(forShortcut: try shortcut("Bad.gdoc", #"{"doc_id":"../x?y"}"#)) == nil)
        #expect(GoogleDrive.webURL(forShortcut: try shortcut("notes.txt", #"{"doc_id":"abc"}"#)) == nil)
    }
}
