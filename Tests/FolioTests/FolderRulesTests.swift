import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioKit
import Testing

@testable import Folio

private func file(_ name: String, size: Int64 = 1000, daysOld: Double = 0, tags: [String] = [], folder: Bool = false) -> RuleFile {
    RuleFile(
        url: URL(fileURLWithPath: "/tmp/in/\(name)"), size: size, modified: Date(timeIntervalSinceNow: -daysOld * 86_400), tags: tags,
        isDirectory: folder)
}

private func rule(_ conditions: [RuleCondition]) -> FolderRule {
    FolderRule(folder: "/tmp/in", conditions: conditions)
}

private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "folio-rules-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return URL(fileURLWithPath: url.resolvingSymlinksInPath().path)
}

@Suite("Folder rules")
struct FolderRulesTests {
    @Test func conditionsAllHaveToHold() {
        let images = rule([RuleCondition(field: .kind, value: "image"), RuleCondition(field: .largerThanMB, value: "1")])
        #expect(RuleMatcher.matches(images, file("a.png", size: 2_000_000)))
        #expect(!RuleMatcher.matches(images, file("a.png", size: 10)))
        #expect(!RuleMatcher.matches(images, file("a.pdf", size: 2_000_000)))

        #expect(RuleMatcher.matches(rule([RuleCondition(field: .extension, value: ".PNG, jpg")]), file("x.jpg")))
        #expect(RuleMatcher.matches(rule([RuleCondition(field: .name, value: "invoice *.pdf")]), file("Invoice 12.pdf")))
        #expect(!RuleMatcher.matches(rule([RuleCondition(field: .name, value: "invoice *.pdf")]), file("Receipt.pdf")))
        #expect(RuleMatcher.matches(rule([RuleCondition(field: .olderThanDays, value: "30")]), file("old.txt", daysOld: 31)))
        #expect(!RuleMatcher.matches(rule([RuleCondition(field: .olderThanDays, value: "30")]), file("new.txt", daysOld: 1)))
        #expect(RuleMatcher.matches(rule([RuleCondition(field: .tag, value: "red")]), file("t.txt", tags: ["Red"])))
        #expect(RuleMatcher.matches(rule([RuleCondition(field: .smallerThanMB, value: "0.5")]), file("s.txt", size: 10)))
        // A number that isn't one never matches, rather than matching everything.
        #expect(!RuleMatcher.matches(rule([RuleCondition(field: .largerThanMB, value: "big")]), file("a.png")))
    }

    @Test func foldersHiddenAndPartialFilesNeverMatch() {
        let any = rule([])
        #expect(RuleMatcher.matches(any, file("a.txt")))
        #expect(!RuleMatcher.matches(any, file(".DS_Store")))
        #expect(!RuleMatcher.matches(any, file("movie.mp4.download")))
        #expect(!RuleMatcher.matches(any, file("Folder", folder: true)))
    }

    @Test func storeRoundTripsAndKeepsAnUnreadableFile() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RuleStore(url: dir.appending(path: "Rules.json"))
        #expect(store.load().isEmpty)
        let rules = [
            FolderRule(
                name: "PDFs", folder: dir.path, conditions: [RuleCondition(field: .kind, value: "pdf")],
                actions: [RuleAction(kind: .tool, value: "pdf.compress", options: ["quality": "small"])])
        ]
        try store.save(rules)
        #expect(store.load() == rules)

        try Data("{ not json".utf8).write(to: store.url)
        #expect(store.load().isEmpty)
        #expect(try Data(contentsOf: store.url.appendingPathExtension("unreadable")) == Data("{ not json".utf8))
    }

    @Test func savesOnlyChangedOptionsAndNeverSecrets() {
        let tool = FolioTool(
            id: "t", title: "T", subtitle: "", symbol: "doc", inputTypes: [.data],
            options: [
                .init(id: "quality", label: "Quality", choices: [("balanced", "Balanced"), ("small", "Small")], defaultValue: "balanced"),
                .text(id: "suffix", label: "Suffix", defaultValue: "copy"),
                .secret(id: "password", label: "Password"),
            ]
        ) { _, _ in [] }
        let chosen = ["quality": "small", "suffix": "copy", "password": "hunter2", "stale": "x"]
        #expect(RuleAction.storedOptions(chosen, for: tool) == ["quality": "small"])
    }

    @Test func libraryAndSystemFoldersAreRefused() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(FolderAutomation.allowed(home.appending(path: "Library/Preferences").path) == nil)
        #expect(FolderAutomation.allowed("/System/Library") == nil)
        #expect(FolderAutomation.allowed(home.appending(path: "Downloads").path) != nil)
    }

    @Test func coversDirectChildrenUnlessSubfoldersAreIncluded() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let automation = FolderAutomation(store: RuleStore(url: dir.appending(path: "Rules.json")))
        automation.save(FolderRule(folder: dir.path, actions: [RuleAction(kind: .tag, value: "x")]))
        #expect(automation.rules(covering: dir.appending(path: "a.txt")).count == 1)
        #expect(automation.rules(covering: dir.appending(path: "sub/a.txt")).isEmpty)
        var deep = automation.rules[0]
        deep.includeSubfolders = true
        automation.save(deep)
        #expect(automation.rules(covering: dir.appending(path: "sub/a.txt")).count == 1)
        automation.setEnabled(false, deep.id)
        #expect(automation.rules(covering: dir.appending(path: "a.txt")).isEmpty)
    }

    @Test func ruleEditsUndoAndRedoOnTheWindowsUndoManager() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let automation = FolderAutomation(store: RuleStore(url: dir.appending(path: "Rules.json")))
        let undo = UndoManager()
        undo.groupsByEvent = false
        func step(_ body: () -> Void) {
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
        }
        let a = FolderRule(name: "A", folder: dir.path)
        let b = FolderRule(name: "B", folder: dir.path)
        step { automation.save(a, undoManager: undo) }
        step { automation.save(b, undoManager: undo) }
        step { automation.setEnabled(false, a.id, undoManager: undo) }
        step { automation.remove(a.id, undoManager: undo) }
        #expect(automation.rules.map(\.name) == ["B"])

        undo.undo()  // the removed rule comes back in its place, still off
        #expect(automation.rules.map(\.name) == ["A", "B"])
        #expect(automation.rules[0].enabled == false)
        undo.undo()
        #expect(automation.rules[0].enabled == true)
        undo.redo()
        undo.redo()
        #expect(automation.rules.map(\.name) == ["B"])
        #expect(RuleStore(url: dir.appending(path: "Rules.json")).load().map(\.name) == ["B"])
    }

    /// The FSEvents path: a file dropped into a watched folder is handled without being asked.
    @Test(.timeLimit(.minutes(1))) func watchesTheFolder() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let automation = FolderAutomation(store: RuleStore(url: dir.appending(path: "Rules.json")))
        automation.save(
            FolderRule(
                name: "Tag text", folder: dir.path, conditions: [RuleCondition(field: .extension, value: "txt")],
                actions: [RuleAction(kind: .tag, value: "Seen")]))
        try await Task.sleep(for: .milliseconds(300))  // let the stream start
        let note = dir.appending(path: "note.txt")
        try Data("hi".utf8).write(to: note)
        for _ in 0..<200 where automation.activity.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(automation.activity.first?.file == "note.txt")
        #expect((try note.resourceValues(forKeys: [.tagNamesKey])).tagNames == ["Seen"])
        automation.remove(automation.rules[0].id)
    }

    /// Tool, tag and move in order, the live preview, then one Undo that reverses all three.
    @Test func runsActionsAndUndoesThem() async throws {
        let dir = try folder()
        let inbox = dir.appending(path: "Inbox")
        let done = dir.appending(path: "Done")
        for url in [inbox, done] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: dir) }
        let json = inbox.appending(path: "data.json")
        try Data(#"{"b":1,"a":[1,2]}"#.utf8).write(to: json)
        try Data("notes".utf8).write(to: inbox.appending(path: "notes.txt"))

        let trash = dir.appending(path: "Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let automation = FolderAutomation(store: RuleStore(url: dir.appending(path: "Rules.json"))) { url in
            let target = trash.appending(path: UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
        let rule = FolderRule(
            name: "JSON", folder: inbox.path, conditions: [RuleCondition(field: .extension, value: "json")],
            actions: [
                RuleAction(kind: .tool, value: "code.formatJSON"), RuleAction(kind: .tag, value: "Folio test"),
                RuleAction(kind: .move, value: done.path),
            ])
        let matches = await FolderAutomation.preview(rule)
        #expect(matches.map(\.lastPathComponent) == ["data.json"])

        automation.runNow(rule, on: matches)
        for _ in 0..<100 where automation.activity.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        let run = try #require(automation.activity.first)
        #expect(run.error == nil, "\(run.error ?? "")")
        let moved = done.appending(path: "data.json")
        #expect(FileManager.default.fileExists(atPath: moved.path))
        #expect((try moved.resourceValues(forKeys: [.tagNamesKey])).tagNames == ["Folio test"])
        let outputs = try FileManager.default.contentsOfDirectory(atPath: inbox.path).filter { $0 != "notes.txt" }
        #expect(outputs.count == 1)  // the formatted copy, left next to where the file was

        // The same rule never handles the same file twice in a session.
        automation.runNow(rule, on: [moved])
        try await Task.sleep(for: .milliseconds(200))
        #expect(automation.activity.count == 1)

        // Undo: back to the inbox, untagged, and the tool's output goes to the Trash (not deleted).
        automation.undo(run.id)
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: json.path) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(FileManager.default.fileExists(atPath: json.path))
        #expect((try json.resourceValues(forKeys: [.tagNamesKey])).tagNames ?? [] == [])
        #expect(automation.activity.first?.undone == true)
        for _ in 0..<100 where (try? FileManager.default.contentsOfDirectory(atPath: trash.path))?.isEmpty != false {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path).sorted() == ["data.json", "notes.txt"])
    }
}
