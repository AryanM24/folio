import AppKit
import FolioKit
import ServiceManagement

/// Folio lives in the menu bar. Close its last window and it leaves the Dock and the app
/// switcher, still running behind the Drop Shelf; open any window and it comes back.
/// Only while the shelf is in the menu bar, so there is always a way back in.
enum DockPresence {
    static func install() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { update() }
        }
        // The closing window is still on screen when this posts; look again once it's gone.
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in update() }
        }
    }

    static func update() {
        let policy: NSApplication.ActivationPolicy = hasWindow || !ShelfController.isEnabled ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // An accessory app's new window opens behind the front app; bring it forward.
        if policy == .regular { NSApp.activate() }
    }

    /// A document, workspace or Settings window, shown or in the Dock. Panels, popovers and the
    /// status item don't count.
    private static var hasWindow: Bool {
        NSApp.windows.contains { ($0.isVisible || $0.isMiniaturized) && $0.canBecomeMain && !($0 is NSPanel) }
    }

    // MARK: Launch at login

    static var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    static func setLaunchesAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Alert.show(error, title: on ? "Couldn't open Folio at login" : "Couldn't stop opening Folio at login")
        }
    }

    /// Opened by the login item: start quietly in the menu bar instead of with a window.
    static var launchedAtLogin: Bool {
        let launchedAsLoginItem: OSType = 0x6C67_6974  // 'lgit', keyAELaunchedAsLoginItem; Swift doesn't import it.
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == launchedAsLoginItem
    }
}
