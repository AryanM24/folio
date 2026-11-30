import AppKit
import FolioConvert
import FolioKit
import SwiftUI

/// "Clipboard": one-click actions for whatever is on the clipboard when the popover opens.
struct ClipboardSection: View {
    var panel: ShelfPanel
    private let key = ShelfPanel.clipboardKey

    var body: some View {
        if let kind = panel.clipboard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Clipboard")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Hero.muted)
                    Spacer(minLength: 8)
                    if panel.busy.contains(key) { ProgressView().controlSize(.small) }
                    Text(panel.notes[key] ?? label(kind))
                        .font(.system(size: 12))
                        .foregroundStyle(Hero.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                HStack(spacing: 4) { actions(kind) }
                    .disabled(panel.busy.contains(key))
            }
            .padding(.horizontal, 16)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Clipboard actions")
        }
    }

    private func label(_ kind: ClipboardKind) -> String {
        switch kind {
        case .image: "Image"
        case .files: "Copied files"
        case .pdf: "PDF"
        case .text: "Text"
        }
    }

    @ViewBuilder private func actions(_ kind: ClipboardKind) -> some View {
        switch kind {
        case .image:
            button("Optimize", panel.optimizeClipboard)
            Menu("Save as") {
                Button("PNG") { panel.saveClipboardImage(as: .png) }
                Button("JPEG") { panel.saveClipboardImage(as: .jpeg) }
                Button("HEIC") { panel.saveClipboardImage(as: .heic) }
            }
            .menuStyle(.button)
            .buttonStyle(.hero(.tertiary, size: .sm))
            .fixedSize()
            button("Copy text", panel.copyClipboardText)
        case .files(let images):
            button("Convert…", panel.convertCopiedFiles)
            if images { button("Make PDF", panel.makePDFOfCopiedImages) }
        case .pdf:
            button("Save PDF", panel.saveClipboardPDF)
            button("Compress", panel.compressClipboardPDF)
        case .text:
            button("Save as PDF", panel.saveClipboardTextAsPDF)
        }
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.hero(.tertiary, size: .sm))
    }
}

/// "Captures": the latest screenshots and screen recordings, each with a thumbnail and actions.
struct CapturesSection: View {
    var panel: ShelfPanel

    var body: some View {
        if !panel.captures.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text("Captures")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Hero.muted)
                    Spacer(minLength: 8)
                    let apps = CaptureRules.App.allCases.filter { panel.captureApps[$0] != nil }
                    if !apps.isEmpty {
                        Text("Includes \(apps.map(\.rawValue).formatted(.list(type: .and))) captures")
                            .font(.system(size: 11))
                            .foregroundStyle(Hero.muted)
                            .lineLimit(1)
                        Menu {
                            ForEach(apps, id: \.self) { app in
                                Button("Open \(app.rawValue)") { panel.open(app) }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 24, height: 24)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("Captures options")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
                VStack(spacing: 0) {
                    ForEach(panel.captures) { capture in
                        CaptureRow(panel: panel, capture: capture)
                    }
                }
                .padding(.horizontal, 8)
            }
            .padding(.bottom, 12)
        }
    }
}

private struct CaptureRow: View {
    var panel: ShelfPanel
    let capture: ShelfPanel.Capture
    @State private var hovered = false
    @State private var thumbnail: NSImage?

    private var key: String { capture.url.path(percentEncoded: false) }

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Hero.surfaceSecondary
                if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFill() }
            }
            .frame(width: 32, height: 32)
            .clipShape(.rect(cornerRadius: Hero.Radius.md))
            VStack(alignment: .leading, spacing: 2) {
                Text(capture.url.lastPathComponent)
                    .font(.system(size: 13))
                    .foregroundStyle(Hero.foreground)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    if panel.busy.contains(key) { ProgressView().controlSize(.mini) }
                    Text(panel.notes[key] ?? CaptureRules.age(from: capture.created))
                        .font(.system(size: 12))
                        .foregroundStyle(Hero.muted)
                        .lineLimit(1)
                    if let app = capture.app, panel.captureApps[app] != nil {
                        Text(app.rawValue)
                            .font(.system(size: 11))
                            .foregroundStyle(Hero.accentSoftForeground)
                            .padding(.horizontal, 6)
                            .background(Hero.accentSoft, in: .rect(cornerRadius: Hero.Radius.sm))
                    }
                }
            }
            Spacer(minLength: 4)
            Menu {
                switch capture.kind {
                case .screenshot:
                    Button("Optimize") { panel.optimize(capture) }
                    Button("Copy text") { panel.copyText(capture) }
                case .recording:
                    Button("Compress") { panel.run(toolID: "media.compress", on: capture) }
                    Button("Make GIF") { panel.run(toolID: "media.makeGIF", on: capture) }
                }
                Button("Convert…") { panel.convert(capture) }
                Divider()
                Button("Show in Finder") { panel.reveal(capture) }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(panel.busy.contains(key))
            .accessibilityLabel("Actions for \(capture.url.lastPathComponent)")
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(hovered ? Hero.default : .clear, in: .rect(cornerRadius: Hero.Radius.lg))
        .contentShape(.rect)
        .onHover { hovered = $0 }
        .animation(Hero.animation, value: hovered)
        .onDrag { NSItemProvider(contentsOf: capture.url) ?? NSItemProvider() }
        .help("Drag to any app")
        .task(id: capture.url) {
            let item = FileItem(
                url: capture.url, name: capture.url.lastPathComponent, isFolder: false, kind: nil, size: nil,
                modified: capture.created, lastUsed: nil, isFavorite: false)
            thumbnail = await ThumbnailCache.shared.load(item, size: CGSize(width: 64, height: 64))
        }
    }
}
