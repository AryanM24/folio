import AppKit
import FolioKit
import SwiftUI

/// The shelf's top row: the mark, what Folio is doing, and the app menu (Settings, login, quit).
struct ShelfHeader: View {
    var center: JobCenter = .shared
    var hide: () -> Void
    private static let mark = ShelfController.glyph

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: Self.mark)
                .renderingMode(.template)
                .foregroundStyle(Hero.foreground)
                .accessibilityHidden(true)
            Text("Folio")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Hero.foreground)
            HStack(spacing: 6) {
                Circle()
                    .fill(center.jobs.isEmpty ? Color(nsColor: .systemGreen) : Hero.accent)
                    .frame(width: 6, height: 6)
                Text(status)
                    .font(.system(size: 12))
                    .foregroundStyle(Hero.muted)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Menu {
                Button("Open Folio", action: ConvertFlow.showWorkspace)
                Button("Settings…") {
                    ConvertFlow.showWorkspace()
                    WorkspaceModel.shared.openSettings()
                }
                Divider()
                Toggle(
                    "Open at Login",
                    isOn: Binding(get: { DockPresence.launchesAtLogin }, set: { DockPresence.setLaunchesAtLogin($0) }))
                Button("Hide from Menu Bar", action: hide)
                Divider()
                Button("Quit Folio") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(Hero.muted)
                    .frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Folio menu")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(height: 44)
    }

    private var status: String {
        let jobs = center.jobs
        guard !jobs.isEmpty else { return "Ready" }
        let what = jobs.count == 1 ? "1 job" : "\(jobs.count) jobs"
        return center.overall.map { "\(what) · \(Int(($0 * 100).rounded()))%" } ?? what
    }
}

/// Four one-click starts under the drop zone.
struct QuickActions: View {
    var panel: ShelfPanel

    var body: some View {
        HStack(spacing: 8) {
            QuickAction(
                title: "Convert", symbol: "arrow.triangle.2.circlepath", help: "Choose files to convert",
                action: panel.convertFiles)
            QuickAction(
                title: "Compress", symbol: "arrow.down.right.and.arrow.up.left", help: "Make files smaller, same format",
                action: panel.compressFiles)
            QuickAction(title: "Make PDF", symbol: "doc.richtext", help: "Turn images into one PDF", action: panel.makePDF)
            QuickAction(title: "Tools", symbol: "square.grid.2x2", help: "Every Folio tool", action: panel.showTools)
        }
        .padding(.horizontal, 12)
    }
}

private struct QuickAction: View {
    let title: String
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .frame(height: 18)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(Hero.foreground)
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .background(hovered ? Hero.surfaceHover : Hero.surfaceSecondary, in: .rect(cornerRadius: Hero.Radius.lg))
            .contentShape(.rect(cornerRadius: Hero.Radius.lg))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}

/// "Open again": the last files opened in Folio, one click back into their editor.
struct RecentFilesSection: View {
    var panel: ShelfPanel

    var body: some View {
        if !panel.recentFiles.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Open again")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Hero.muted)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
                VStack(spacing: 0) {
                    ForEach(panel.recentFiles, id: \.self) { url in RecentFileRow(url: url) { panel.open(url) } }
                }
                .padding(.horizontal, 8)
            }
            .padding(.bottom, 12)
        }
    }
}

private struct RecentFileRow: View {
    let url: URL
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false)))
                    .resizable()
                    .frame(width: 20, height: 20)
                Text(url.lastPathComponent)
                    .font(.system(size: 13))
                    .foregroundStyle(Hero.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text(url.deletingLastPathComponent().lastPathComponent)
                    .font(.system(size: 12))
                    .foregroundStyle(Hero.muted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(hovered ? Hero.default : .clear, in: .rect(cornerRadius: Hero.Radius.lg))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .help("Open in Folio, or drag to any app")
        .accessibilityHint("Opens the file in Folio")
    }
}
