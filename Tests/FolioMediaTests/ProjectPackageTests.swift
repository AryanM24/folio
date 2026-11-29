import AVFoundation
import FolioKit
import Testing

@testable import FolioMedia

@Suite("Project package", .timeLimit(.minutes(1)))
struct ProjectPackageTests {
    @Test("Media is copied in, paths go relative, and the package still opens after it moves")
    func roundTrip() async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try await TestMedia.video(in: folder, seconds: 1, width: 160, height: 90)
        let project = folder.appending(path: "talk.folio-video")
        _ = try await VideoAgent.create(project, sources: [video], request: Data())

        let info = try #require(
            try JSONSerialization.jsonObject(with: try await VideoAgent.exportPackage(project, to: nil)) as? [String: Any])
        let package = URL(filePath: try #require(info["package"] as? String))
        #expect(package.lastPathComponent == "talk.folio-package" && info["files_copied"] as? Int == 1)
        let inside = package.appending(path: "talk.folio-video")
        #expect(FileManager.default.fileExists(atPath: package.appending(path: "Media/" + video.lastPathComponent).path))
        let saved = try ProjectFile.decode(try Data(contentsOf: inside))
        #expect(saved.sources[0].relativePath == "Media/" + video.lastPathComponent)
        #expect(saved.sources[0].path.hasPrefix(package.path))

        // Move the package and delete the original footage: sources resolve inside the moved folder.
        let moved = folder.appending(path: "elsewhere/Moved.folio-package")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: package, to: moved)
        try FileManager.default.removeItem(at: video)
        let opened = try VideoAgent.load(moved.appending(path: "talk.folio-video"))
        let source = try #require(opened.sources.first)
        #expect(source.path == moved.appending(path: "Media/" + video.lastPathComponent).path(percentEncoded: false))
        if case .found = source.resolve() {} else { Issue.record("the copied source isn't found at its new place") }
        #expect(ProjectPackage.projectFile(in: moved)?.lastPathComponent == "talk.folio-video")

        // The editor's store does the same when the document's file URL is set.
        let store = await ProjectStore(project: saved)
        await store.rebase(onto: moved)
        #expect(await store.project.sources[0].path == source.path)
    }

    @Test("It never replaces a folder, leaves nothing behind on failure, and keeps missing media as it was")
    func refusals() async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var p = Project()
        p.sources = [
            MediaSource(
                name: "gone.mov", path: folder.appending(path: "gone.mov").path, kind: .video, duration: Time(value: 1, timescale: 1))
        ]
        let target = folder.appending(path: "x.folio-package")
        let report = try await ProjectPackage.create(p, at: target)
        #expect(report.missing == ["gone.mov"] && report.copied == 0)
        await #expect(throws: FolioError.self) { _ = try await ProjectPackage.create(p, at: target) }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("partial") }
        #expect(leftovers.isEmpty)
    }
}
