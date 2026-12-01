import AppKit
import FolioIntelligence
import FolioKit
import Quartz

/// App-level hooks SwiftUI doesn't expose: autosave timing, Finder Quick Actions, Dock drops,
/// the menu-bar Drop Shelf, and the Quick Look panel's data source for the workspace.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let log = Log.make("App")
    /// Opened by the login item, so Folio starts in the menu bar without a window.
    private var quietLaunch = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Save edits about a second after the user pauses, instead of AppKit's default
        // of several seconds. Writes are atomic (temp file + rename), so a crash or
        // power loss mid-save never leaves a half-written file.
        NSDocumentController.shared.autosavingDelay = 1
        // Files open as tabs, so a new file's window must appear in place, not zoom open
        // like a new window. Set before any window exists; sheets still animate.
        UserDefaults.standard.register(defaults: ["NSAutomaticWindowAnimationsEnabled": false])
        WindowSnapshots.enableIfRequested()
        // The launch event is only readable while launching.
        quietLaunch = DockPresence.launchedAtLogin
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Finder > Quick Actions and the Services menu call `runTool(_:userData:error:)`.
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        MenuVisibility.install()
        WindowTabs.install()
        // Smart names in batch rename, only where the on-device model can run.
        if SmartNames.isAvailable { RenameSheet.suggestNames = { try await SmartNames.suggestNames(for: $0) } }
        ShelfController.shared.update()
        FinderConvert.shared.update()
        JobCenter.shared.listen()
        Updater.shared.start()
        if quietLaunch, ShelfController.isEnabled {
            // SwiftUI has opened the workspace by now; put it away.
            Task { @MainActor in
                NSApp.windows.filter { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }.forEach { $0.close() }
            }
        }
        DockPresence.install()
    }

    /// Clicking Folio in Finder, Spotlight or Launchpad while it runs only in the menu bar.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows else { return true }
        ConvertFlow.showWorkspace()
        return false
    }

    /// A downloaded update replaces this copy as Folio quits.
    func applicationWillTerminate(_ notification: Notification) {
        Updater.shared.installIfReady()
    }

    /// `folio://` links, and files dropped on the Dock icon (or opened from Finder). Holding ⌥ converts instead.
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.filter { $0.scheme?.lowercased() == "folio" }.prefix(5).forEach(FolioLinkHandler.handle)
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        switch DockDrop.route(NSEvent.modifierFlags) {
        case .convert: ConvertFlow.present(files)
        case .open: files.forEach(WorkspaceModel.shared.openFile)
        }
    }

    /// Quit fast: documents are already saved as you type, so there is nothing to wait for
    /// beyond AppKit's own final autosave of any still-dirty document.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // The Quick Look panel looks for a controller along the responder chain, which ends at
    // the app delegate. The workspace's selection is the only thing Folio previews.
    // The panel calls these on the main thread.
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { !QuickLook.shared.urls.isEmpty }
    }
    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = QuickLook.shared }
    }
    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = nil }
    }

    /// Entry point for every `NSServices` item in Info.plist. `userData` is a `FolioTool.id`.
    @objc func runTool(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let tool = ToolCatalog.tool(id: userData) else {
            log.error("Unknown service tool \(userData, privacy: .public)")
            error.pointee = "Unknown tool" as NSString
            return
        }
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        ToolRunner.shared.start(tool, inputs: urls)
    }

    /// Finder › Quick Actions › Convert with Folio…
    @objc func convertFiles(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        ConvertFlow.present(Self.fileURLs(pasteboard))
    }

    /// Finder › Quick Actions › Compress with Folio: same format, balanced, straight to the result card.
    @objc func compressFiles(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        ConvertFlow.compress(Self.fileURLs(pasteboard))
    }

    private static func fileURLs(_ pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}
