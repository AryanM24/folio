import AppKit
import FolioKit
import Testing

@testable import Folio

/// Space support's pure logic: thumbnail budgets, change detection for polled folders,
/// and reading the `space` CLI's output.
@Suite struct SpaceTests {
    // MARK: Streaming-aware decisions

    @Test func localFilesAlwaysGetThumbnails() {
        #expect(ThumbnailPolicy.allows(onSpace: false, size: 5 << 30, madeInFolder: 10_000))
    }

    @Test func spaceThumbnailsAreBudgetedAndSizeCapped() {
        #expect(ThumbnailPolicy.allows(onSpace: true, size: 1 << 20, madeInFolder: 0))
        #expect(ThumbnailPolicy.allows(onSpace: true, size: nil, madeInFolder: ThumbnailPolicy.spaceBudget - 1))
        #expect(!ThumbnailPolicy.allows(onSpace: true, size: 1 << 20, madeInFolder: ThumbnailPolicy.spaceBudget))
        #expect(!ThumbnailPolicy.allows(onSpace: true, size: ThumbnailPolicy.spaceMaxBytes + 1, madeInFolder: 0))
    }

    @Test func pollingDiffsMetadata() {
        let t = Date(timeIntervalSince1970: 1000)
        let old = ["a": SpacePoller.Entry(size: 1, modified: t), "b": SpacePoller.Entry(size: 2, modified: t)]
        // The first listing is a baseline.
        #expect(SpacePoller.diff(old: nil, new: old).changed.isEmpty)
        var new = old
        new["b"] = SpacePoller.Entry(size: 3, modified: t)
        new["c"] = SpacePoller.Entry(size: 1, modified: t)
        new["a"] = nil
        let diff = SpacePoller.diff(old: old, new: new)
        #expect(diff.changed == ["b", "c"])
        #expect(diff.removed == ["a"])
        #expect(SpacePoller.diff(old: old, new: old).changed.isEmpty)
    }

    // MARK: CLI output

    @Test func readsJSONHistory() {
        let json = """
            [{"at":"2026-11-29T10:00:00Z","size":2048,"user":"ada@example.com"},
             {"at":"2026-11-30T09:30:00Z","size":4096,"user":"bob@example.com"}]
            """
        let versions = SpaceHistory.parseVersions(json)
        #expect(versions.map(\.at) == ["2026-11-30T09:30:00Z", "2026-11-29T10:00:00Z"])
        #expect(versions[0].size == 4096)
        #expect(versions[1].who == "ada@example.com")
        #expect(SpaceHistory.parseVersions(#"{"versions":[{"timestamp":1795000000000,"bytes":5}]}"#).first?.size == 5)
    }

    @Test func readsTextHistory() {
        let text = """
            2026-11-29T10:00:00Z  12 KB  ada@example.com
            2026-11-29 08:15:00 1048576 by bob
            VERSION  TIME  SIZE
            """
        let versions = SpaceHistory.parseVersions(text)
        #expect(versions.count == 2)
        #expect(versions[0].size == 12_000 && versions[0].who == "ada@example.com")
        #expect(versions[1].size == 1_048_576 && versions[1].who == "bob")
        #expect(versions[1].at == "2026-11-29T08:15:00Z")
        #expect(SpaceHistory.parseVersions("").isEmpty)
        #expect(SpaceHistory.parseVersions("not a history").isEmpty)
    }

    @Test func mapsDrivesToBucketsAndPaths() {
        let ids = SpaceHistory.parseDriveIDs(#"[{"id":"drv_1","name":"Work"},{"id":"drv_2","name":"Photos"}]"#)
        let work = SpaceDrive(name: "work", url: URL(fileURLWithPath: "/Users/me/Space/work"))
        #expect(SpaceHistory.bucket(for: work, ids: ids) == "drv_1")
        #expect(SpaceHistory.bucket(for: SpaceDrive(name: "New", url: work.url), ids: ids) == "New")
        #expect(SpaceHistory.parseDriveIDs("garbage").isEmpty)
        #expect(SpaceHistory.relativePath(of: URL(fileURLWithPath: "/Users/me/Space/work/a/b.txt"), in: work) == "a/b.txt")
    }

    @Test func readsWhoami() {
        #expect(SpaceHistory.parseWhoami("ada@example.com\n") == "ada@example.com")
        #expect(SpaceHistory.parseWhoami("Logged in as: ada@example.com") == "ada@example.com")
        #expect(SpaceHistory.parseWhoami("  \n") == nil)
    }

    @Test func copiesNeverOverwrite() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "folio-space-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "Report.docx")
        let version = SpaceVersion(at: "2026-11-29T10:00:00Z", date: SpaceHistory.parseDate("2026-11-29T10:00:00Z"), size: nil, who: nil)
        let first = SpaceHistory.copyURL(of: file, at: version)
        #expect(first.lastPathComponent.hasPrefix("Report (Space 2026-11-"))
        #expect(first.pathExtension == "docx")
        try Data().write(to: first)
        #expect(SpaceHistory.copyURL(of: file, at: version) != first)
    }

    @Test func refusesArgumentsThatLookLikeOptions() {
        #expect(SpaceHistory.isSafeArgument("Reports/q3.pdf"))
        #expect(!SpaceHistory.isSafeArgument("-rf"))
        #expect(!SpaceHistory.isSafeArgument("--at"))
        #expect(!SpaceHistory.isSafeArgument(""))
        #expect(SpaceHistory.isTimestamp("2026-11-29T17:36:54Z"))
        #expect(SpaceHistory.isTimestamp("2026-11-29 17:36:54"))
        #expect(SpaceHistory.isTimestamp("2026-11-29T17:36:54.123+05:30"))
        #expect(!SpaceHistory.isTimestamp("--force"))
        #expect(!SpaceHistory.isTimestamp("2026; rm"))
    }
}
