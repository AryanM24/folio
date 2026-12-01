import AppKit
import FolioConvert
import FolioKit
import SwiftUI
import UniformTypeIdentifiers

/// The menu-bar Drop Shelf: the Folio glyph in the status bar. Drop files on it, or into
/// its popover, to open the Convert panel; the popover also lists the last few results.
///
/// Shown by default. "Hide from menu bar" lives in the popover (Settings belongs to another
/// pane); ⌘K › "Show Drop Shelf in menu bar" brings it back.
final class ShelfController: NSObject, NSDraggingDestination, NSPopoverDelegate {
    static let shared = ShelfController()
    static let key = "convert.showShelf"

    private var item: NSStatusItem?
    private let popover = NSPopover()
    private var drawn = IconState.idle
    private var watching = false

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            shared.update()
            DockPresence.update()
        }
    }

    /// Adds or removes the status item to match the setting. Also starts whatever automation
    /// was left on (auto-optimize), which runs while Folio is open whether or not the shelf shows.
    func update() {
        AutoOptimizer.shared.update()
        FolderAutomation.shared.start()
        if Self.isEnabled, item == nil {
            install()
        } else if !Self.isEnabled, let item {
            popover.performClose(nil)
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    private func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = item.button else { return }
        button.image = Self.glyph
        button.setAccessibilityLabel("Folio Drop Shelf")
        button.toolTip = "Drop files to convert"
        button.target = self
        button.action = #selector(toggle(_:))
        // The status button's window forwards drags to its delegate; the button itself can't be subclassed.
        button.window?.registerForDraggedTypes([.fileURL])
        button.window?.delegate = self
        popover.behavior = .transient
        popover.delegate = self
        ShelfPanel.shared.close = { [weak self] in self?.popover.performClose(nil) }
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let hosting = NSHostingController(
            rootView: ShelfView(history: .shared) { [weak self] urls in
                self?.convert(urls)
            } hide: {
                ShelfController.isEnabled = false
            })
        // Captures arrive after the popover opens; let it grow with them.
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        self.item = item
        drawn = .idle
        redrawIcon()
        if !watching {
            watching = true
            watchJobs()
        }
    }

    // MARK: Job progress on the icon

    /// What the icon shows: the plain glyph, or a ring around it (whole percents, so a redraw means a visible change).
    enum IconState: Equatable {
        case idle, indeterminate, progress(Int)
    }

    /// Redraws the icon from `JobCenter`, at most 10 times a second: after a change it waits
    /// 100 ms, draws the latest state, then watches again.
    private func watchJobs() {
        withObservationTracking {
            _ = JobCenter.shared.jobs.map(\.fraction)
        } onChange: { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(100))
                self?.redrawIcon()
                self?.watchJobs()
            }
        }
    }

    private func redrawIcon() {
        let jobs = JobCenter.shared
        let state: IconState = jobs.jobs.isEmpty ? .idle : jobs.overall.map { .progress(Int(($0 * 100).rounded())) } ?? .indeterminate
        guard state != drawn else { return }
        drawn = state
        item?.button?.image = Self.icon(state)
    }

    /// The glyph with a thin ring (22 pt) around it; still a template image, so the menu bar tints it.
    static func icon(_ state: IconState) -> NSImage {
        guard state != .idle else { return glyph }
        let mark = glyph
        let image = NSImage(size: NSSize(width: 22, height: 22), flipped: false) { _ in
            mark.draw(in: NSRect(x: 5, y: 5, width: 12, height: 12))
            let center = NSPoint(x: 11, y: 11)
            func arc(_ fraction: Double, alpha: CGFloat) {
                let path = NSBezierPath()
                path.appendArc(
                    withCenter: center, radius: 9.5, startAngle: 90, endAngle: 90 - 360 * fraction, clockwise: true)
                path.lineWidth = 1.5
                path.lineCapStyle = .round
                NSColor.black.withAlphaComponent(alpha).setStroke()
                path.stroke()
            }
            arc(1, alpha: 0.3)
            switch state {
            case .progress(let percent): arc(max(Double(percent) / 100, 0.02), alpha: 1)
            default: arc(0.25, alpha: 1)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Folio, working"
        return image
    }

    @objc private func toggle(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func convert(_ urls: [URL]) {
        popover.performClose(nil)
        ConvertFlow.present(urls)
    }

    // MARK: Drops on the status item

    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        item?.button?.highlight(true)
        return fileURLs(sender).isEmpty ? [] : .copy
    }

    func draggingExited(_ sender: (any NSDraggingInfo)?) { item?.button?.highlight(false) }

    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        item?.button?.highlight(false)
        let urls = fileURLs(sender)
        guard !urls.isEmpty else { return false }
        convert(urls)
        return true
    }

    private func fileURLs(_ info: any NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// The folded F from the brand shapes, as an 18 pt template image; the fold at half
    /// opacity keeps it readable once the menu bar tints it.
    static var glyph: NSImage {
        let mark = ZStack {
            FolioGlyphSheet().fill(.black)
            FolioGlyphFold().fill(.black.opacity(0.5))
        }
        // The glyph fills about 55 % of its 64-unit tile; a 29 pt tile makes it 16 pt tall.
        .frame(width: 29, height: 29)
        .frame(width: 18, height: 18)
        let renderer = ImageRenderer(content: mark)
        renderer.scale = 2
        let image = renderer.nsImage ?? NSImage(systemSymbolName: "doc", accessibilityDescription: nil)!
        image.isTemplate = true
        image.accessibilityDescription = "Folio"
        return image
    }
}

extension ShelfController: NSWindowDelegate {
    func popoverWillShow(_ notification: Notification) { ShelfPanel.shared.opened() }
    func popoverDidClose(_ notification: Notification) { ShelfPanel.shared.closed() }
}

/// The shelf's popover: status and the app menu, a drop zone, quick actions, the clipboard,
/// captures, files to open again, recent results and automations.
struct ShelfView: View {
    var history: ConvertHistory
    var optimizer: AutoOptimizer = .shared
    var automation: FolderAutomation = .shared
    var panel: ShelfPanel = .shared
    var drop: ([URL]) -> Void = { _ in }
    var hide: () -> Void = {}
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShelfHeader(hide: hide)
            Rectangle().fill(Hero.separator).frame(height: 1)
            dropZone.padding(12)
            QuickActions(panel: panel).padding(.bottom, 16)
            ClipboardSection(panel: panel).padding(.bottom, 16)
            RunningRow()
            CapturesSection(panel: panel)
            RecentFilesSection(panel: panel)
            Text("Converted")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Hero.muted)
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
            if history.rows.isEmpty {
                Text("Converted files show up here")
                    .font(.system(size: 12))
                    .foregroundStyle(Hero.muted)
                    .padding(.horizontal, 16)
                    .frame(height: 32)
            } else {
                VStack(spacing: 0) {
                    ForEach(history.rows) { row in RecentRow(row: row) }
                }
                .padding(.horizontal, 8)
            }
            Rectangle().fill(Hero.separator).frame(height: 1).padding(.top, 12)
            VStack(alignment: .leading, spacing: 0) {
                AutoOptimizeSection(optimizer: optimizer)
                RulesRow(automation: automation)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Rectangle().fill(Hero.separator).frame(height: 1)
            HStack(spacing: 4) {
                Button("Open Folio", action: ConvertFlow.showWorkspace)
                    .buttonStyle(.hero(.ghost, size: .sm))
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.hero(.ghost, size: .sm))
                    .keyboardShortcut("q")
            }
            .padding(8)
        }
        .frame(width: 320)
    }

    private var dropZone: some View {
        Button {
            ConvertFlow.present([])
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "arrow.down.doc")
                    .font(.system(size: 18))
                    .foregroundStyle(targeted ? Hero.accentSoftForeground : Hero.muted)
                    .padding(.bottom, 4)
                Text("Drop files to convert")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(targeted ? Hero.accentSoftForeground : Hero.foreground)
                Text("or click to choose")
                    .font(.system(size: 12))
                    .foregroundStyle(Hero.muted)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 96)
            .background(targeted ? Hero.accentSoft : Hero.surfaceSecondary, in: .rect(cornerRadius: Hero.Radius.xl))
            .overlay {
                RoundedRectangle(cornerRadius: Hero.Radius.xl)
                    .strokeBorder(targeted ? Hero.accent : Hero.border, style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: [6, 4]))
            }
            .contentShape(.rect(cornerRadius: Hero.Radius.xl))
        }
        .buttonStyle(.plain)
        .dropDestination(for: URL.self) { urls, _ in
            drop(urls)
            return !urls.isEmpty
        } isTargeted: {
            targeted = $0
        }
        .accessibilityLabel("Choose files to convert")
    }
}

private struct RecentRow: View {
    let row: ConvertRow
    @State private var hovered = false

    var body: some View {
        Button {
            if let output = row.output { NSWorkspace.shared.activateFileViewerSelecting([output]) }
        } label: {
            HStack(spacing: 8) {
                Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                Text(row.name)
                    .font(.system(size: 13))
                    .foregroundStyle(Hero.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if let out = row.bytesOut {
                    Text(ConvertSummary.change(row.bytesIn, out))
                        .font(.system(size: 12))
                        .foregroundStyle(Hero.muted)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(hovered ? Hero.default : .clear, in: .rect(cornerRadius: Hero.Radius.lg))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .onDrag { row.output.flatMap(NSItemProvider.init(contentsOf:)) ?? NSItemProvider() }
        .help("Show in Finder, or drag to any app")
        .accessibilityLabel("\(row.name), \(row.bytesOut.map { ConvertSummary.sizes(row.bytesIn, $0) } ?? "")")
        .accessibilityHint("Shows the file in Finder")
    }

    private var icon: NSImage {
        NSWorkspace.shared.icon(for: row.output.flatMap { UTType(filenameExtension: $0.pathExtension) } ?? .data)
    }
}
