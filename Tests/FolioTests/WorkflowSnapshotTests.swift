import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioAgent
import FolioKit
import SwiftUI
import Testing

@testable import Folio

/// Renders the rename sheet, the Automations view and the rule editor to PNGs, the same way
/// `ConvertSnapshotTests` does. Off by default:
/// `FOLIO_CONVERT_SNAPSHOTS=build/snapshots make test` (add `FOLIO_APPEARANCE=dark` for dark).
@Suite("Workflow snapshots", .enabled(if: ProcessInfo.processInfo.environment["FOLIO_CONVERT_SNAPSHOTS"] != nil))
struct WorkflowSnapshotTests {
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FOLIO_CONVERT_SNAPSHOTS"] ?? "/tmp")
    let dark = ProcessInfo.processInfo.environment["FOLIO_APPEARANCE"] == "dark"

    @Test func renameSheet() async throws {
        let photos = URL(fileURLWithPath: "/Users/you/Pictures/Trip")
        let urls = ["IMG_0412.HEIC", "IMG_0413.HEIC", "IMG_0414.HEIC", "notes.txt", "IMG_0415.HEIC"].map { photos.appending(path: $0) }
        try await write(
            RenameSheet(urls: urls, rule: RenameRule(template: "Lisbon {n:2}", find: "IMG_", replace: "")) { _ in }, "rename-sheet")
    }

    @Test func automations() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "folio-snap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let automation = FolderAutomation(store: RuleStore(url: dir.appending(path: "Rules.json")))
        // A scratch folder named like the real one, so the snapshot never watches ~/Downloads.
        let downloads = dir.appending(path: "Downloads")
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        for name in ["Beach.jpg", "Dinner.png", "Skyline.heic"] { try Data(count: 6_000_000).write(to: downloads.appending(path: name)) }
        let rule = FolderRule(
            name: "Shrink big photos", folder: downloads.path,
            conditions: [RuleCondition(field: .kind, value: "image"), RuleCondition(field: .largerThanMB, value: "5")],
            actions: [RuleAction(kind: .tool, value: "image.resize"), RuleAction(kind: .tag, value: "Shrunk")])
        automation.save(rule)
        let defaults = try #require(UserDefaults(suiteName: "folio-snap-\(UUID().uuidString)"))
        try await write(
            AutomationsView(optimizer: AutoOptimizer(defaults: defaults), automation: automation).frame(width: 720, height: 520),
            "automations")
        try await write(RuleEditor(rule: rule) { _, _ in }, "rule-editor")
        automation.remove(rule.id)
    }

    @Test func settingsAndCommandMenu() async throws {
        let model = WorkspaceModel.shared
        for pane in [SettingsPane.general, .automations, .about] {
            model.openSettings(pane)
            let window = HStack(spacing: 0) {
                WorkspaceSidebar(model: model).frame(width: 240)
                SettingsPage(pane: pane)
            }
            try await write(window.frame(width: 1000, height: 640), "settings-\(pane.rawValue)")
        }
        model.closeSettings()
        try await write(CommandPalette(model: model).frame(width: 900, height: 640), "command-menu")
    }

    @Test func menuBarShelf() async throws {
        let job = JobCenter.shared.begin("Converting Trip.mov to MP4") {}
        JobCenter.shared.update(job, fraction: 0.42)
        ShelfPanel.shared.opened()
        try await Task.sleep(for: .seconds(2))
        try await write(ShelfView(history: .shared).frame(width: 296), "menu-bar-shelf")
        ShelfPanel.shared.closed()
        JobCenter.shared.end(job)
    }

    @Test func startSomething() async throws {
        try await write(StartRow(model: .shared).padding(24).frame(width: 1000), "start-something")
    }

    private func write<V: View>(_ view: V, _ name: String) async throws {
        let root = view.background(Hero.background).environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        try await Task.sleep(for: .milliseconds(600))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(rep.representation(using: .png, properties: [:])).write(
            to: folder.appending(path: name + (dark ? "-dark" : "") + ".png"))
    }
}
