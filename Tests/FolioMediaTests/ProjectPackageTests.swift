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

    @Test("Files that aren't media, links, fake LUTs and denied paths are never copied, and each is reported")
    func vetting() async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try await TestMedia.video(in: folder, seconds: 1, width: 160, height: 90)
        let secret = folder.appending(path: "id_rsa")
        try Data("-----BEGIN PRIVATE KEY-----".utf8).write(to: secret)
        let link = folder.appending(path: "link.mov")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: video)
        let denied = folder.appending(path: "denied/clip.mov")
        try FileManager.default.createDirectory(at: denied.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: video, to: denied)
        let fakeLUT = folder.appending(path: "show.cube")
        try Data("not a lut".utf8).write(to: fakeLUT)

        func source(_ url: URL) -> MediaSource {
            MediaSource(name: url.lastPathComponent, path: url.path, kind: .video, duration: Time(value: 1, timescale: 1))
        }
        var p = Project()
        p.sources = [source(video), source(secret), source(link), source(denied)]
        var clip = Clip(content: .color(.black), duration: Time(value: 1, timescale: 1))
        clip.effects = [Effect(.lut(LUTReference(name: "show", path: fakeLUT.path)))]
        try p.append([clip], track: p.tracks[0].id)

        let report = try await ProjectPackage.create(
            p, at: folder.appending(path: "out.folio-package"),
            permit: { url in
                if url.path.contains("/denied/") { throw FolioError("denied folder") }
            })
        #expect(report.copied == 1)
        let reasons = Dictionary(uniqueKeysWithValues: report.skipped.map { ($0.name, $0.reason) })
        #expect(reasons["id_rsa"]?.contains("not an audio, video or image") == true)
        #expect(reasons["link.mov"]?.contains("symbolic link") == true)
        #expect(reasons["clip.mov"]?.contains("denied folder") == true)
        #expect(reasons["show"]?.contains("not a .cube") == true)
        let media = try FileManager.default.contentsOfDirectory(atPath: report.folder.appending(path: "Media").path)
        #expect(media == [video.lastPathComponent])
        #expect(!FileManager.default.fileExists(atPath: report.folder.appending(path: "LUTs").path))
    }
}
