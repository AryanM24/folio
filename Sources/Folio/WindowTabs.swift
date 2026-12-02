import AppKit
import FolioKit
import SwiftUI

/// One window, many tabs, the way a browser does it: Home first, then the workspace pages and
/// every open file, in a strip Folio draws in the title bar row, right of the traffic lights.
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
                    if isTab(window) { resizeStrips() }
                }
            }
        }
        // ⌘W on a page tab closes that tab, not the workspace window under it.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w"
            else { return event }
            let handled = MainActor.assumeIsolated {
                let workspace = WorkspaceModel.shared
                guard let key = NSApp.keyWindow, isHome(key), key.attachedSheet == nil, let page = workspace.page else { return false }
                workspace.closeTab(page)
                return true
            }
            return handled ? nil : event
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
        let workspace = WorkspaceModel.shared
        return [homeTitle] + workspace.pages.map(workspace.tabTitle) + docs.map(\.title)
    }

    private static func isTab(_ window: NSWindow) -> Bool {
        isHome(window) || docs.contains { $0 === window }
    }

    // MARK: Actions

    /// Brings the Home tab forward, opening the workspace if it was closed.
    static func showHome() {
        // Not while tests drive the workspace model with no app running.
        guard NSApplication.shared.isRunning else { return }
        if let home { select(home) } else { ConvertFlow.showWorkspace() }
    }

    /// The + menu: a new file in the library, opened in its own tab.
    static func newFile(_ kind: NewFile) {
        WorkspaceModel.shared.create(kind, inCurrentFolder: false)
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

    /// Next (+1) or previous (-1) tab, wrapping around: Home, the pages, then the files.
    static func cycle(_ step: Int) {
        let workspace = WorkspaceModel.shared
        // Home is page nil, each page its index, then one entry per file window.
        let pages: [Int?] = [nil] + workspace.pages.indices.map { $0 }
        let count = pages.count + docs.count
        let current: Int? =
            selected.map(isHome) == true
            ? (workspace.page.map { $0 + 1 } ?? 0) : docs.firstIndex { $0 === selected }.map { $0 + pages.count }
        guard count > 1, let current else { return }
        let next = (current + step + count) % count
        if next < pages.count { workspace.selectTab(pages[next]) } else { select(docs[next - pages.count]) }
    }

    static func moveToNewWindow(_ id: ObjectIdentifier) {
        guard let window = window(id), docs.contains(where: { $0 === window }) else { return }
        if selected === window, let next = neighbor(of: window) { select(next) }
        docs.removeAll { $0 === window }
        detached.insert(id)
        window.titlebarAccessoryViewControllers.removeAll { $0.identifier == stripID }
        window.titleVisibility = .visible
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
        // Switching tabs is instant: no zoom as the tab's window comes forward.
        window.animationBehavior = .none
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
            configureHome(window)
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

    /// An empty toolbar gives the workspace's title row the editors' height, so the traffic
    /// lights and tabs sit at the same spot in every tab.
    static func configureHome(_ window: NSWindow) {
        window.tabbingMode = .disallowed
        if window.toolbar == nil { window.toolbar = NSToolbar(identifier: "folio.home") }
        window.toolbarStyle = .unified
        addStrip(to: window)
    }

    /// Every tab window carries the strip at the left of its title row, where the title was;
    /// an editor's own toolbar items keep the rest of the row.
    private static func addStrip(to window: NSWindow) {
        guard !window.titlebarAccessoryViewControllers.contains(where: { $0.identifier == stripID }) else { return }
        window.tabbingMode = .disallowed
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        let accessory = NSTitlebarAccessoryViewController()
        accessory.identifier = stripID
        accessory.layoutAttribute = .leading
        let strip = NSHostingView(rootView: TabStrip())
        strip.frame.size = NSSize(width: stripWidth(in: window), height: TabStrip.height)
        accessory.view = strip
        window.addTitlebarAccessoryViewController(accessory)
    }

    /// Wide enough for every tab at full width, but never more than half the window, so the
    /// editor's toolbar keeps room. Tabs shrink to fit below that.
    private static func stripWidth(in window: NSWindow) -> CGFloat {
        if isHome(window) { return max(240, window.frame.width - 100) }
        let count = CGFloat(1 + WorkspaceModel.shared.pages.count + docs.count)
        return min(count * (TabStrip.tabWidth + 4) + 40, max(240, window.frame.width * 0.5))
    }

    private static func resizeStrips() {
        for window in windows {
            guard let strip = window.titlebarAccessoryViewControllers.first(where: { $0.identifier == stripID })?.view else { continue }
            let width = stripWidth(in: window)
            if strip.frame.width != width { strip.frame.size.width = width }
        }
    }

    /// Pushes tab titles and selection to the strip.
    static func refresh() {
        let tabs = docs.map {
            TabsModel.Tab(id: ObjectIdentifier($0), title: $0.title, edited: $0.isDocumentEdited, path: $0.representedURL?.path)
        }
        if model.tabs != tabs { model.tabs = tabs }
        let current = selected.map(ObjectIdentifier.init)
        if model.selected != current { model.selected = current }
        let onHome = selected.map(isHome) ?? false
        if model.homeSelected != onHome { model.homeSelected = onHome }
        resizeStrips()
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
}

/// Sets up the workspace window's title row as soon as it has one.
struct HomeTabs<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content.background(WindowReader { WindowTabs.configureHome($0) })
    }
}

/// The tabs: Home, the workspace pages, the open files, and + for something new. Rounded pills
/// in the title row, the selected one filled like the sidebar's active row.
struct TabStrip: View {
    /// The title row with a toolbar in it, which every tab window has.
    static let height: CGFloat = 52
    static let tabWidth: CGFloat = 180
    static let titleWidth: CGFloat = 132
    private var tabs: TabsModel { WindowTabs.model }
    private var workspace: WorkspaceModel { .shared }

    var body: some View {
        let onHome = tabs.homeSelected
        HStack(spacing: 4) {
            PillTab(
                title: WindowTabs.homeTitle, icon: .symbol("house"), selected: onHome && workspace.page == nil,
                open: { workspace.selectTab(nil) })
            ForEach(Array(workspace.pages.enumerated()), id: \.offset) { index, page in
                PillTab(
                    title: workspace.tabTitle(page), icon: .symbol(workspace.tabSymbol(page)),
                    selected: onHome && workspace.page == index,
                    open: { workspace.selectTab(index) }, close: { workspace.closeTab(index) })
            }
            ForEach(tabs.tabs) { tab in
                PillTab(
                    title: tab.title, icon: tab.path.map(Icon.file) ?? .symbol("doc"), selected: tab.id == tabs.selected,
                    edited: tab.edited, open: { WindowTabs.select(tab.id) }, close: { WindowTabs.close(tab.id) },
                    moveOut: { WindowTabs.moveToNewWindow(tab.id) })
            }
            NewTabMenu()
            Spacer(minLength: 0)
        }
        .padding(.trailing, 8)
        .frame(height: Self.height)
        // The workspace's title row is taller than an editor's; keep the tabs level with the traffic lights.
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// +: a new file of any kind, or an existing one, each opening in a tab.
private struct NewTabMenu: View {
    var body: some View {
        Menu {
            Section("New") {
                ForEach(NewFile.allCases) { kind in
                    Button(kind.title, systemImage: symbol(kind)) { WindowTabs.newFile(kind) }
                }
            }
            Divider()
            Button("Open File…", systemImage: "folder") { WorkspaceModel.shared.showOpenPanel() }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Hero.muted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.leading, 2)
        .help("New tab")
        .accessibilityLabel("New tab")
    }

    private func symbol(_ kind: NewFile) -> String {
        switch kind {
        case .document: "doc.text"
        case .spreadsheet: "tablecells"
        case .text: "chevron.left.forwardslash.chevron.right"
        case .markdown: "text.alignleft"
        case .latex: "function"
        case .pdf: "doc.richtext"
        case .video: "film"
        }
    }
}

private enum Icon {
    case symbol(String)
    case file(String)
}

/// One tab: icon, title, and a close button on hover or when selected (a dot when edited).
private struct PillTab: View {
    let title: String
    let icon: Icon
    let selected: Bool
    var edited = false
    let open: () -> Void
    var close: (() -> Void)?
    var moveOut: (() -> Void)?
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 6) {
            iconView
            Text(title)
                .font(.system(size: 12, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? Hero.foreground : Hero.muted)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: TabStrip.titleWidth, alignment: .leading)
            if close != nil { trailing }
        }
        .padding(.leading, 10)
        .padding(.trailing, close == nil ? 10 : 4)
        // As wide as the title, up to a limit, like Safari's compact tabs.
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: 30)
        .background(
            selected ? Hero.default : hovered ? Hero.surfaceHover : .clear,
            in: .rect(cornerRadius: Hero.Radius.lg, style: .continuous)
        )
        .contentShape(.rect(cornerRadius: Hero.Radius.lg))
        .onHover { hovered = $0 }
        .onTapGesture(perform: open)
        .animation(Hero.animation, value: hovered)
        .help(title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(edited ? "\(title), edited" : title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Open", open)
        .contextMenu {
            if let close { Button("Close Tab", action: close) }
            if let moveOut { Button("Move to New Window", action: moveOut) }
        }
    }

    @ViewBuilder private var iconView: some View {
        switch icon {
        case .file(let path):
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 16, height: 16)
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? Hero.foreground : Hero.muted)
                .frame(width: 16)
        }
    }

    /// Close on hover or when selected; otherwise a dot for unsaved changes.
    @ViewBuilder private var trailing: some View {
        if hovered || selected, let close {
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Hero.muted)
            .help("Close Tab")
            .accessibilityLabel("Close \(title)")
        } else {
            Circle()
                .fill(Hero.muted)
                .frame(width: 6, height: 6)
                .frame(width: 20, height: 20)
                .opacity(edited ? 1 : 0)
        }
    }
}

/// Hands a SwiftUI view its window once it has one.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView { Probe(found: found) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        let found: (NSWindow) -> Void
        init(found: @escaping (NSWindow) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found(window) }
        }
    }
}
