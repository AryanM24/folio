import AppKit

/// One window, many tabs: the workspace is the first tab, called Home, and every file you
/// open becomes a tab beside it instead of a window of its own, the way Figma keeps its
/// files next to the file browser.
///
/// Editors stay `DocumentGroup` scenes (autosave, Versions and Recent Items come from
/// `NSDocument`); this only moves each new document window into the workspace's tab group
/// as it appears. Tabs can still be dragged out into their own window, and stay there.
enum WindowTabs {
    static let homeTitle = "Home"

    /// Windows already placed, so a tab the user dragged out isn't pulled back in.
    private static var placed = Set<ObjectIdentifier>()

    static func install() {
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated { adopt(window) }
        }
        // Files opened together (from Finder, or several at once) don't all become key, so
        // also sweep after each event. A dozen windows at most, and placed ones are skipped.
        NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { sweep() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            let id = ObjectIdentifier(window)
            MainActor.assumeIsolated { _ = placed.remove(id) }
        }
    }

    /// The workspace window, if it's open.
    static var home: NSWindow? {
        NSApp.windows.first(where: isHome)
    }

    static func isHome(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.hasPrefix(WorkspaceWindow.id) == true
    }

    /// Brings the Home tab forward, opening the workspace if it was closed.
    static func showHome() {
        if let home {
            home.makeKeyAndOrderFront(nil)
        } else {
            ConvertFlow.showWorkspace()
        }
    }

    private static func sweep() {
        for window in NSApp.windows where window.isVisible && !placed.contains(ObjectIdentifier(window)) && !isHome(window) {
            adopt(window)
        }
    }

    /// Set while the workspace is being opened for a window, so the sweep doesn't ask twice.
    private static var waitingForHome = false

    private static func adopt(_ window: NSWindow) {
        if isHome(window) {
            label(window)
            return
        }
        let id = ObjectIdentifier(window)
        guard !placed.contains(id), isEditor(window) else { return }
        placed.insert(id)
        guard let home else {
            // The workspace was closed: open it; the sweep tabs this window in once it exists.
            placed.remove(id)
            if !waitingForHome {
                waitingForHome = true
                ConvertFlow.showWorkspace()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { waitingForHome = false } }
            }
            return
        }
        label(home)
        guard home.tabGroup?.windows.contains(window) != true else { return }
        // New tabs go last, so Home stays first and files keep the order they were opened in.
        let last = home.tabGroup?.windows.last ?? home
        let wasKey = window.isKeyWindow
        last.addTabbedWindow(window, ordered: .above)
        if wasKey { window.makeKeyAndOrderFront(nil) }
    }

    /// Document windows only: not panels, sheets, Settings or the capture HUD.
    private static func isEditor(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel), window.sheetParent == nil, window.styleMask.contains(.titled) else { return false }
        return NSDocumentController.shared.document(for: window) != nil
    }

    private static func label(_ home: NSWindow) {
        if home.tab.title != homeTitle { home.tab.title = homeTitle }
    }
}
