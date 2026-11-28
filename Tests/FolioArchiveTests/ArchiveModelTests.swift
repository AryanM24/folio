import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioKit
import Testing

@testable import FolioArchive
@testable import FolioConvert

@Suite("Archive window", .timeLimit(.minutes(1)))
struct ArchiveModelTests {
    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "folio-archive-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `photos/a.jpg`, `photos/raw/b.dng`, `readme.txt` zipped as `photos.zip` in `root`.
    static func zip(in root: URL) throws -> URL {
        let photos = root.appending(path: "photos")
        try FileManager.default.createDirectory(at: photos.appending(path: "raw"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: photos.appending(path: "a.jpg"))
        try Data("bb".utf8).write(to: photos.appending(path: "raw/b.dng"))
        try Data("read me".utf8).write(to: root.appending(path: "readme.txt"))
        let zip = root.appending(path: "photos.zip")
        try LibArchive.create([photos, root.appending(path: "readme.txt")], to: zip, format: .zip)
        return zip
    }

    @Test("The outline nests entries, implies missing folders and lists folders first")
    func tree() {
        let file = { (path: String) in LibArchive.Entry(path: path, kind: .file, size: 1, modified: nil, isEncrypted: false) }
        let nodes = ArchiveNode.tree([file("z.txt"), file("docs/b.md"), file("docs/A.md"), file("a.txt")])
        #expect(nodes.map(\.name) == ["docs", "a.txt", "z.txt"])
        #expect(nodes[0].isFolder && nodes[0].entry == nil)
        #expect(nodes[0].children?.map(\.id) == ["docs/A.md", "docs/b.md"])
        #expect(nodes[1].children == nil)
    }

    @Test("Lists a zip and extracts the selection next to it, unwrapping a single top-level folder")
    @MainActor func extractSelected() async throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ArchiveModel(url: try Self.zip(in: root))
        await model.load()
        #expect(model.failure == nil)
        #expect(model.nodes.map(\.name) == ["photos", "readme.txt"])

        let out = root.appending(path: "out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        await model.extract(["photos/raw"], into: out)
        let folder = try #require(model.lastExtracted)
        #expect(folder.lastPathComponent == "photos")
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "raw/b.dng").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "a.jpg").path))
        // Several top-level items go into a folder named after the archive.
        await model.extract(nil, into: out)
        #expect(model.lastExtracted?.lastPathComponent == "photos 2")
        #expect(FileManager.default.fileExists(atPath: out.appending(path: "photos 2/readme.txt").path))

        let copy = try #require(await model.temporaryCopy(of: "readme.txt"))
        #expect(try String(contentsOf: copy, encoding: .utf8) == "read me")
        model.cleanUp()
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    @Test("archive.create packs a folder without .DS_Store; archive.extract unpacks it next to the archive")
    func tools() async throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appending(path: "project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: project.appending(path: "main.swift"))
        try Data("junk".utf8).write(to: project.appending(path: ".DS_Store"))
        let create = try #require(ArchiveTools.all.first { $0.id == "archive.create" })
        let extract = try #require(ArchiveTools.all.first { $0.id == "archive.extract" })
        #expect(create.accepts(URL(fileURLWithPath: project.path)))

        let archive = try #require(try await create.run([project], ["format": "7z"]).first)
        #expect(archive.lastPathComponent == "project.7z")
        #expect(try LibArchive.list(archive).entries.map(\.path).sorted() == ["project", "project/main.swift"])

        try FileManager.default.removeItem(at: project)
        let unpacked = try #require(try await extract.run([archive], [:]).first)
        #expect(unpacked.lastPathComponent == "project")
        #expect(FileManager.default.fileExists(atPath: unpacked.appending(path: "main.swift").path))
    }
}
