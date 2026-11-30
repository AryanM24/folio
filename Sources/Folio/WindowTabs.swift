import AppKit
import FolioKit
import SwiftUI

/// One window, many tabs, the way Figma does it: Home first, then every open file, in a strip
/// Folio draws itself.
///
/// Each tab is still its own `NSWindow`, so `DocumentGroup` keeps autosave, Versions and Recent
/// Items. Only the selected tab is on screen, at one shared frame, and every tab window carries
/// the same strip, so switching reads as one window. AppKit's own window tabbing is off: its tab
/// bar can't be hidden or restyled.
enum WindowTabs {
    static let homeTitle = "Home"
    static let model = TabsModel()

    /// File windows in tab order. Home isn't in here: it's always the first tab.
    private static var docs: [NSWindow] = []
    /// Files moved out to a window of their own, never pulled back in.
    private static var detached = Set<ObjectIdentifier>()
    private static weak var selected: NSWindow?
    /// The frame every tab shares, outside full screen.
    private static var frame: NSRect?
    private static let stripID = NSUserInterfaceItemIdentifier("folio.tabs")

    static func install() {
        NSWindow.allowsAutomaticWindowTabbing = false
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                adopt(window)
                // A hidden tab brought forward some other way (Window menu, Folio Workspace).
                if isTab(window), window !== selected { select(window) }
            }
        }
        // Files opened together (from Finder, or several at once) don't all become key, so
        // also sweep after each event. A dozen windows at most.
        center.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { sweep() }
        }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let window = note.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    if window === selected, !window.styleMask.contains(.fullScreen) { frame = window.frame }
                }
            }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated { remove(window) }
        }
    }

    // MARK: Tabs

    /// The workspace window, if it's open.
    static var home: NSWindow? {
        NSApp.windows.first(where: isHome)
    }

    static func isHome(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue.hasPrefix(WorkspaceWindow.id) == true
    }

    /// Every tab window in strip order, Home first.
    static var windows: [NSWindow] {
        (home.map { [$0] } ?? []) + docs
    }

    /// Tab titles in strip order, for snapshots and tests.
    static var titles: [String] {
        [homeTitle] + docs.map(\.title)
    }

    private static func isTab(_ window: NSWindow) -> Bool {
        isHome(window) || docs.contains { $0 === window }
    }

    // MARK: Actions

    /// Brings the Home tab forward, opening the workspace if it was closed.
    static func showHome() {
        if let home { select(home) } else { ConvertFlow.showWorkspace() }
    }

    /// The strip's +: Home, where Start something makes a new file.
    static func newTab() {
        showHome()
        WorkspaceModel.shared.go(.home)
    }

    static func select(_ id: ObjectIdentifier) {
        if let window = window(id) { select(window) }
    }

    /// Closes a tab the way its close button would, asking to save first if needed.
    static func close(_ id: ObjectIdentifier) {
        guard let window = window(id) else { return }
        select(window)
        window.performClose(nil)
    }

    /// Next (+1) or previous (-1) tab, wrapping around.
    static func cycle(_ step: Int) {
        let all = windows
        guard all.count > 1, let current = all.firstIndex(where: { $0 === selected }) else { return }
        select(all[(current + step + all.count) % all.count])
    }

    static func moveToNewWindow(_ id: ObjectIdentifier) {
        guard let window = window(id), docs.contains(where: { $0 === window }) else { return }
        if selected === window, let next = neighbor(of: window) { select(next) }
        docs.removeAll { $0 === window }
        detached.insert(id)
        window.titlebarAccessoryViewControllers.removeAll { $0.identifier == stripID }
        if let frame { window.setFrame(frame.offsetBy(dx: 32, dy: -32), display: false) }
        window.makeKeyAndOrderFront(nil)
        refresh()
    }

    // MARK: Placement

    private static func window(_ id: ObjectIdentifier) -> NSWindow? {
        windows.first { ObjectIdentifier($0) == id }
    }

    /// Shows one tab at the shared frame and hides the one it replaces.
    private static func select(_ window: NSWindow) {
        let previous = selected
        selected = window
        if let frame, window.frame != frame, !window.styleMask.contains(.fullScreen) {
            window.setFrame(frame, display: false)
        }
        if !window.isVisible || !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
        // Hidden after the new tab is up, so nothing flashes in between.
        if let previous, previous !== window, previous.isVisible { previous.orderOut(nil) }
        if frame == nil, !window.styleMask.contains(.fullScreen) { frame = window.frame }
        refresh()
    }

    private static func sweep() {
        for window in NSApp.windows where window.isVisible && !isTab(window) { adopt(window) }
        refresh()
    }

    private static func adopt(_ window: NSWindow) {
        if isHome(window) {
            window.tabbingMode = .disallowed
            return
        }
        guard !detached.contains(ObjectIdentifier(window)), !isTab(window), isEditor(window) else { return }
        docs.append(window)
        addStrip(to: window)
        if window.isKeyWindow || selected == nil {
            select(window)
        } else {
            window.orderOut(nil)
        }
    }

    private static func remove(_ window: NSWindow) {
        detached.remove(ObjectIdentifier(window))
        guard isTab(window) else { return }
        let next = neighbor(of: window)
        docs.removeAll { $0 === window }
        if selected === window {
            selected = nil
            if let next { select(next) }
        }
        refresh()
    }

    /// The tab that takes over when this one goes: the one to its right, else to its left.
    private static func neighbor(of window: NSWindow) -> NSWindow? {
        let all = windows
        guard let index = all.firstIndex(where: { $0 === window }) else { return nil }
        let rest = all.filter { $0 !== window }
        return rest.isEmpty ? nil : rest[min(index, rest.count - 1)]
    }

    /// Document windows only: not panels, sheets, Settings or the capture HUD.
    private static func isEditor(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel), window.sheetParent == nil, window.styleMask.contains(.titled) else { return false }
        return NSDocumentController.shared.document(for: window) != nil
    }

    private static func addStrip(to window: NSWindow) {
        guard !window.titlebarAccessoryViewControllers.contains(where: { $0.identifier == stripID }) else { return }
        window.tabbingMode = .disallowed
        let accessory = NSTitlebarAccessoryViewController()
        accessory.identifier = stripID
        accessory.layoutAttribute = .bottom
        let strip = NSHostingView(rootView: TabStrip(inset: 0))
        strip.frame.size.height = TabStrip.height
        accessory.view = strip
        window.addTitlebarAccessoryViewController(accessory)
    }

    /// Pushes tab titles and selection to the strip.
    private static func refresh() {
        let tabs = docs.map {
            TabsModel.Tab(id: ObjectIdentifier($0), title: $0.title, edited: $0.isDocumentEdited, path: $0.representedURL?.path)
        }
        if model.tabs != tabs { model.tabs = tabs }
        let current = selected.map(ObjectIdentifier.init)
        if model.selected != current { model.selected = current }
        let onHome = selected.map(isHome) ?? false
        if model.homeSelected != onHome { model.homeSelected = onHome }
        align()
    }

    /// Editors with a toolbar have a taller title row than those without. Each strip pads its
    /// top to the tallest one, and so does Home's, so the tabs never move when you switch.
    private static func align() {
        let strips = docs.compactMap { window -> (NSWindow, NSHostingView<TabStrip>)? in
            guard !window.styleMask.contains(.fullScreen),
                let accessory = window.titlebarAccessoryViewControllers.first(where: { $0.identifier == stripID }),
                let strip = accessory.view as? NSHostingView<TabStrip>
            else { return nil }
            return (window, strip)
        }
        let rows = strips.map { window, strip in window.frame.height - window.contentLayoutRect.maxY - strip.frame.height }
        guard let top = rows.max() else { return }
        for ((_, strip), row) in zip(strips, rows) where strip.rootView.inset != top - row {
            strip.rootView = TabStrip(inset: top - row)
            strip.frame.size.height = TabStrip.height + top - row
        }
        if model.titleRow != top { model.titleRow = top }
    }
}

/// What the strip draws. Kept apart from the windows so SwiftUI redraws only on real changes.
@Observable
final class TabsModel {
    struct Tab: Equatable, Identifiable {
        let id: ObjectIdentifier
        let title: String
        let edited: Bool
        let path: String?
    }

    var tabs: [Tab] = []
    var selected: ObjectIdentifier?
    var homeSelected = false
    /// The tallest editor title row, so Home's strip lines up with theirs.
    var titleRow: CGFloat = 32
}

/// Home's copy of the strip, once a file is open. It's drawn in the page, under the title row
/// where the editors carry theirs, because the workspace sidebar runs to the top of the window
/// and would cover a title bar accessory.
struct HomeTabs<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let model = WindowTabs.model
        VStack(spacing: 0) {
            if !model.tabs.isEmpty {
                TabStrip(inset: model.titleRow)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
            content
        }
        .ignoresSafeArea(edges: model.tabs.isEmpty ? [] : .top)
    }
}

/// The tab strip under the title bar: Home, the open files, and + for a new one.
struct TabStrip: View {
    static let height: CGFloat = 36
    /// Space above the tabs, to line up with the other windows' strips.
    let inset: CGFloat
    private var model: TabsModel { WindowTabs.model }

    var body: some View {
        HStack(spacing: 4) {
            HomeTab(selected: model.homeSelected)
            ForEach(model.tabs) { tab in
                FileTab(tab: tab, selected: tab.id == model.selected)
            }
            Button(action: WindowTabs.newTab) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Hero.muted)
            .help("New Tab")
            .accessibilityLabel("New Tab")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .padding(.top, inset)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Hero.separator).frame(height: 1)
        }
    }
}

/// The selected tab gets a neutral fill; others show a lighter one on hover.
private struct TabChrome: ViewModifier {
    let selected: Bool
    let hovered: Bool

    func body(content: Content) -> some View {
        content
            .frame(height: 28)
            .background {
                RoundedRectangle(cornerRadius: Hero.Radius.md, style: .continuous)
                    .fill(selected ? Hero.default : hovered ? Hero.default.opacity(0.5) : .clear)
            }
            .contentShape(Rectangle())
            .animation(Hero.animation, value: hovered)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct HomeTab: View {
    let selected: Bool
    @State private var hovered = false

    var body: some View {
        Image(systemName: selected ? "house.fill" : "house")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(selected ? Hero.foreground : Hero.muted)
            .frame(width: 36)
            .modifier(TabChrome(selected: selected, hovered: hovered))
            .onHover { hovered = $0 }
            .onTapGesture(perform: WindowTabs.showHome)
            .help(WindowTabs.homeTitle)
            .accessibilityLabel(WindowTabs.homeTitle)
    }
}

private struct FileTab: View {
    let tab: TabsModel.Tab
    let selected: Bool
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            icon
            Text(tab.title)
                .font(.system(size: 12, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? Hero.foreground : Hero.muted)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(minWidth: 96, maxWidth: 200)
        .modifier(TabChrome(selected: selected, hovered: hovered))
        .onHover { hovered = $0 }
        .onTapGesture { WindowTabs.select(tab.id) }
        .help(tab.path ?? tab.title)
        .accessibilityLabel(tab.edited ? "\(tab.title), edited" : tab.title)
        .contextMenu {
            Button("Close Tab") { WindowTabs.close(tab.id) }
            Button("Move to New Window") { WindowTabs.moveToNewWindow(tab.id) }
        }
    }

    @ViewBuilder private var icon: some View {
        if let path = tab.path {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .frame(width: 16, height: 16)
        } else {
            Image(systemName: "doc").font(.system(size: 12)).foregroundStyle(Hero.muted).frame(width: 16)
        }
    }

    /// Close on hover or when selected; otherwise a dot for unsaved changes.
    @ViewBuilder private var trailing: some View {
        if hovered || selected {
            Button {
                WindowTabs.close(tab.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Hero.muted)
            .help("Close Tab")
            .accessibilityLabel("Close \(tab.title)")
        } else {
            Circle()
                .fill(Hero.muted)
                .frame(width: 6, height: 6)
                .frame(width: 20, height: 20)
                .opacity(tab.edited ? 1 : 0)
        }
    }
}
