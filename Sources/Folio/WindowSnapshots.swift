import AppKit
import SwiftUI

/// Development aid: writes a PNG of each window shortly after it becomes key.
///
/// Enabled only when `FOLIO_SNAPSHOT_DIR` is set, e.g. through `scripts/snapshot.sh`:
/// ```sh
/// scripts/snapshot.sh path/to/file.pdf   # → build/snapshots/<window title>.png
/// ```
/// The app draws its own view hierarchy into a bitmap, so this needs no
/// screen-recording permission and works in CI. Used for README screenshots
/// and for checking UI changes without a display.
enum WindowSnapshots {
    static func enableIfRequested() {
        guard let dir = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT_DIR"] else { return }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        switch ProcessInfo.processInfo.environment["FOLIO_APPEARANCE"] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let delay = Double(ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT_DELAY"] ?? "") ?? 1.5
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated { write(window, to: folder) }
            }
        }
        // FOLIO_SNAPSHOT_PAGES=1: open Recent and Tools as tabs, then come back to Home.
        if ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT_PAGES"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                MainActor.assumeIsolated {
                    let workspace = WorkspaceModel.shared
                    workspace.openTab(.recent)
                    workspace.openTab(.tools)
                    workspace.selectTab(nil)
                }
            }
        }
        // Windows that never become key (the app opened behind another one) are written once too.
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 2) {
            MainActor.assumeIsolated {
                for window in NSApp.windows where window.isVisible && window.frame.width > 200 { write(window, to: folder) }
                writeShelf(to: folder)
                // FOLIO_SNAPSHOT_CLOSE=1: close every window, then record whether Folio left the Dock.
                guard ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT_CLOSE"] == "1" else { return }
                NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.forEach { $0.close() }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    let policy = NSApp.activationPolicy() == .accessory ? "accessory" : "regular"
                    try? Data("\(policy)\n".utf8).write(to: folder.appending(path: "dock-after-close.txt"))
                }
            }
        }
    }

    /// The menu-bar popover, drawn off screen.
    private static func writeShelf(to folder: URL) {
        let view = ShelfView(history: .shared)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, NSApp.effectiveAppearance.name == .darkAqua ? .dark : .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let dark = ProcessInfo.processInfo.environment["FOLIO_APPEARANCE"] == "dark"
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
            let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: folder.appending(path: "Drop Shelf\(dark ? " (dark)" : "").png"))
    }

    private static func write(_ window: NSWindow, to folder: URL) {
        // The theme frame (contentView's superview) includes the title bar and toolbar.
        guard let view = window.contentView?.superview ?? window.contentView,
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return }
        // Always 2x, so screenshots stay sharp on Retina displays whatever screen the app runs on.
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        let name = window.title.isEmpty ? "window-\(window.windowNumber)" : window.title
        let dark = ProcessInfo.processInfo.environment["FOLIO_APPEARANCE"] == "dark"
        let safe = name.replacingOccurrences(of: "/", with: "-") + (dark ? " (dark)" : "")
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(safe).png"))
        // Which tabs share this window, Home first, for checking WindowTabs without a display.
        var tabs = WindowTabs.titles.joined(separator: " | ")
        // Where the traffic lights and the strip sit, to check they line up.
        if let close = window.standardWindowButton(.closeButton),
            let strip = window.titlebarAccessoryViewControllers.first(where: { $0.identifier?.rawValue == "folio.tabs" })?.view
        {
            let lights = close.convert(close.bounds, to: nil)
            let row = strip.convert(strip.bounds, to: nil)
            let height = window.frame.height
            tabs += "\nlights midY \(height - lights.midY), strip \(height - row.maxY)…\(height - row.minY)"
        }
        try? Data((tabs + "\n").utf8).write(to: folder.appending(path: "\(safe).tabs.txt"))
    }
}
