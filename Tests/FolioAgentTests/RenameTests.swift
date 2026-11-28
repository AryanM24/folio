import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioConvert
import Testing

@testable import FolioAgent

@Suite("Batch rename")
struct RenameTests {
    let a = URL(fileURLWithPath: "/tmp/batch/Holiday Photo.JPG")
    let b = URL(fileURLWithPath: "/tmp/batch/scan.pdf")

    private func name(_ url: URL, _ rule: RenameRule, index: Int = 0, facts: RenameFacts = RenameFacts()) throws -> String {
        try BatchRename.newName(for: url, index: index, rule: rule, facts: facts, now: Date(timeIntervalSince1970: 0))
    }

    @Test func tokensBuildTheBaseNameAndKeepTheExtension() throws {
        #expect(try name(a, RenameRule(template: "{name}-{n:3}")) == "Holiday Photo-001.JPG")
        #expect(try name(a, RenameRule(template: "{parent} {n}", start: 9), index: 2) == "batch 11.JPG")
        #expect(try name(b, RenameRule(template: "{name} ({pages} pages)"), facts: RenameFacts(pages: 12)) == "scan (12 pages).pdf")
        #expect(try name(b, RenameRule(template: "{ext}-{name}")) == "pdf-scan.pdf")
    }

    @Test func findAndReplaceRunsFirst() throws {
        #expect(try name(a, RenameRule(find: "holiday ", replace: "")) == "Photo.JPG")
        #expect(
            try name(a, RenameRule(template: "{n:2} {name}", find: #"(\w+) (\w+)"#, replace: "$2 $1", regex: true))
                == "01 Photo Holiday.JPG")
        #expect(throws: RenameError.self) { try name(a, RenameRule(find: "(", regex: true)) }
    }

    @Test func datesAndDurations() throws {
        let day = Date(timeIntervalSince1970: 86_400 * 365)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let expected = calendar.component(.year, from: day)
        #expect(try name(a, RenameRule(template: "{created:yyyy}"), facts: RenameFacts(created: day)) == "\(expected).JPG")
        // No EXIF date: falls back to the creation date.
        #expect(try name(a, RenameRule(template: "{captured:yyyy}"), facts: RenameFacts(created: day)) == "\(expected).JPG")
        #expect(BatchRename.durationText(45) == "45s")
        #expect(BatchRename.durationText(65) == "1m05s")
        #expect(BatchRename.durationText(3725) == "1h02m05s")
    }

    @Test func unusableNamesAreRefused() {
        for template in ["", "  ", ".hidden", "a/b", "a:b", "{nope}", "{name"] {
            #expect(throws: RenameError.self, "\(template)") { try name(a, RenameRule(template: template)) }
        }
    }

    @Test func conflictsAreSkippedNeverOverwritten() {
        let c = URL(fileURLWithPath: "/tmp/batch/c.txt")
        let d = URL(fileURLWithPath: "/tmp/batch/d.txt")
        let taken = URL(fileURLWithPath: "/tmp/batch/same.txt")
        // Both would be "same.txt", which also exists on disk.
        let plan = BatchRename.plan([c, d], rule: RenameRule(template: "same"), exists: { $0 == taken })
        #expect(plan.map(\.status) == [.conflict, .conflict])

        // Two files that would get one name: the second is the conflict.
        let both = BatchRename.plan([c, d], rule: RenameRule(template: "x"), exists: { _ in false })
        #expect(both.map(\.status) == [.rename, .conflict])

        // Renaming onto another file in the batch is a conflict even before it moves.
        let chain = BatchRename.plan([c, d], rule: RenameRule(find: "c", replace: "d"), exists: { _ in false })
        #expect(chain[0].status == .conflict)
        #expect(chain[1].status == .unchanged)

        // A change of case only is the same file, so it isn't a conflict.
        let upper = BatchRename.plan([c], rule: RenameRule(template: "C"), exists: { _ in true })
        #expect(upper[0].status == .rename && upper[0].to.lastPathComponent == "C.txt")
    }

    @Test func applyMovesFilesAndSkipsNamesTakenSincePlanning() throws {
        let folder = try makeTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try ["one.txt", "two.txt", "three.txt"].map { name in
            let url = folder.appending(path: name)
            try Data(name.utf8).write(to: url)
            return url
        }
        let plan = BatchRename.plan(files, rule: RenameRule(template: "file {n}"))
        #expect(plan.allSatisfy { $0.status == .rename })
        // Something else takes "file 3.txt" between preview and apply.
        let late = folder.appending(path: "file 3.txt")
        try Data("keep".utf8).write(to: late)

        let (done, failed) = BatchRename.apply(plan)
        #expect(done.count == 2 && failed.count == 1)
        #expect(try Data(contentsOf: late) == Data("keep".utf8))
        #expect(try Data(contentsOf: folder.appending(path: "file 1.txt")) == Data("one.txt".utf8))
        #expect(FileManager.default.fileExists(atPath: files[2].path))

        // A case-only rename works on a case-insensitive volume.
        let caseOnly = BatchRename.plan([folder.appending(path: "file 1.txt")], rule: RenameRule(template: "FILE 1"))
        #expect(BatchRename.apply(caseOnly).done.count == 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.contains("FILE 1.txt"))
    }

    @Test func agentRenameIsADryRunByDefault() async throws {
        let folder = try makeTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "draft.txt")
        try Data("x".utf8).write(to: file)
        let context = ToolContext(policy: PathPolicy(roots: [folder]))

        let preview = try await MCPTools.rename.call(Arguments(["paths": [.string(file.path)], "template": "final"]), context)
        #expect(preview.structured["dry_run"] == true)
        #expect(preview.structured["renames"]?.array?.first?["status"] == "planned")
        #expect(FileManager.default.fileExists(atPath: file.path))

        let applied = await Agent.rename([file.path], rule: RenameRule(template: "final"), dryRun: false, context: context)
        #expect(applied.structured["renames"]?.array?.first?["status"] == "renamed")
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "final.txt").path))
        #expect(MCPTools.all.contains { $0.name == "folio_rename" })
    }

    @Test func agentRenameStaysInsideAllowedFolders() async throws {
        let allowed = try makeTempFolder()
        let outside = try makeTempFolder()
        defer { for url in [allowed, outside] { try? FileManager.default.removeItem(at: url) } }
        let file = outside.appending(path: "secret.txt")
        try Data("x".utf8).write(to: file)
        let output = await Agent.rename(
            [file.path], rule: RenameRule(template: "moved"), dryRun: false, context: ToolContext(policy: PathPolicy(roots: [allowed])))
        #expect(output.isError)
        #expect(output.structured["renames"]?.array?.first?["error"]?["code"] == "PATH_NOT_ALLOWED")
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}
