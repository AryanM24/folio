import AppKit
import FolioConvert
import FolioKit
import Quartz
public import SwiftUI

/// The preview window for files Folio shows but doesn’t edit: Quick Look (`QLPreviewView`), the orbitable
/// ``Model3DView`` for 3D files, or ``FontSpecimen`` for fonts, with Inspect, Convert and Open With in the
/// toolbar (and Install for fonts).
public struct PreviewView: View {
    let document: PreviewDocument
    @Environment(\.documentConfiguration) private var configuration

    public init(document: PreviewDocument) { self.document = document }

    public var body: some View {
        if let url = configuration?.fileURL {
            PreviewScreen(url: url).id(url)
        } else {
            ContentUnavailableView(
                "Open a file to preview", systemImage: FileKind.preview.symbol,
                description: Text("Choose File › Open… to look at a Pages, Keynote, PowerPoint, font or 3D file."))
        }
    }
}

struct PreviewScreen: View {
    let url: URL
    @State private var info: FileInfo?
    @State private var showsInfo = false
    @State private var converting: Format?
    @State private var saved: URL?
    @State private var failure: String?
    @State private var installed: FontFile.InstallResult?
    @State private var installing = false
    @Environment(\.undoManager) private var undoManager

    /// 3D files get a live SceneKit view and fonts a specimen; everything else goes to Quick Look.
    var isModel: Bool { Format.detect(url)?.family == .model }
    var isFont: Bool { FileKind.kind(for: url) == .font }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if isModel {
                    Model3DView(url: url)
                } else if isFont {
                    FontSpecimen(url: url)
                } else {
                    QuickLookView(url: url)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if saved != nil || failure != nil || installed != nil {
                StatusBar {
                    if let failure { Text(failure).foregroundStyle(Hero.danger).lineLimit(1) }
                    if let installed {
                        Text(installed == .installed ? "Installed for your account" : "Already installed").foregroundStyle(Hero.muted)
                        if installed == .installed {
                            Button("Undo") { uninstall() }
                                .buttonStyle(.plain)
                                .foregroundStyle(Hero.accentSoftForeground)
                        }
                    }
                    Spacer()
                    if let saved {
                        Button("Saved “\(saved.lastPathComponent)” · Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([saved])
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Hero.accentSoftForeground)
                    }
                }
            }
        }
        .frame(minWidth: 480, minHeight: 360)
        .background(Hero.background)
        .overlay {
            if let converting { BusyOverlay(LocalizedStringKey("Converting to \(converting.title)…")) }
        }
        .toolbar { toolbar }
        .task { info = await Engine.inspect(url) }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if isFont {
                Button {
                    install()
                } label: {
                    Label("Install", systemImage: "plus.circle")
                }
                .help("Make this font available in every app, for your account")
                .disabled(installing || installed != nil)
            }
            Button {
                showsInfo.toggle()
            } label: {
                Label("Inspect", systemImage: "info.circle")
            }
            .help("What this file is")
            .popover(isPresented: $showsInfo, arrowEdge: .bottom) { InspectPopover(url: url, info: info) }

            let targets = info?.targets ?? []
            Menu {
                ForEach(targets.filter { $0.to != info?.format }, id: \.to) { target in
                    Button(target.to.title) { convert(to: target.to) }
                }
            } label: {
                Label("Convert", systemImage: "arrow.triangle.2.circlepath")
            }
            .help(targets.isEmpty ? "Folio can’t convert this file yet" : "Save a copy in another format")
            .disabled(targets.allSatisfy { $0.to == info?.format } || converting != nil)

            Menu {
                let apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
                ForEach(apps, id: \.self) { app in
                    Button(FileManager.default.displayName(atPath: app.path)) {
                        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                    }
                }
                if apps.isEmpty { Text("No other app opens this file") }
            } label: {
                Label("Open With", systemImage: "arrow.up.forward.app")
            }
            .help("Open in another app")
        }
    }

    /// Registers the font in place for this user; Undo (here or Edit › Undo) unregisters it.
    private func install() {
        installing = true
        failure = nil
        Task {
            defer { installing = false }
            do {
                let result = try await FontFile.background { [url] in try FontFile.install(url) }
                installed = result
                guard result == .installed, let undoManager else { return }
                undoManager.registerUndo(withTarget: undoManager) { _ in uninstall() }
                undoManager.setActionName("Install Font")
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func uninstall() {
        guard installed == .installed else { return }
        Task {
            do {
                try await FontFile.background { [url] in try FontFile.uninstall(url) }
                installed = nil
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func convert(to target: Format) {
        converting = target
        failure = nil
        Task {
            let report = await Engine.run(ConvertRequest(inputs: [url], target: target))
            converting = nil
            guard let result = report.results.first else { return }
            if let output = result.output, result.status == .ok {
                saved = URL(fileURLWithPath: output)
            } else {
                failure = result.error?.message ?? "Folio couldn’t convert this file."
            }
        }
    }
}

/// Kind, size and the facts the engine reads (pages, dimensions, entries…).
struct InspectPopover: View {
    let url: URL
    let info: FileInfo?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(url.lastPathComponent).font(.system(size: 13, weight: .semibold)).lineLimit(2)
            InspectorSection("File") {
                row("Kind", info?.format?.title ?? url.pathExtension.uppercased())
                row("Size", ByteCountFormatter.string(fromByteCount: info?.bytes ?? 0, countStyle: .file))
            }
            if let meta = info?.meta, !meta.isEmpty {
                InspectorSection("Details") {
                    ForEach(meta.keys.sorted(), id: \.self) { key in row(Self.label(key), Self.text(meta[key]!)) }
                }
            }
            if let targets = info?.targets, !targets.isEmpty {
                InspectorSection("Converts to") {
                    Text(targets.map(\.to.title).joined(separator: ", ")).font(.system(size: 12)).foregroundStyle(Hero.foreground)
                }
            }
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Hero.muted)
            Spacer(minLength: 12)
            Text(value).foregroundStyle(Hero.foreground).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.system(size: 12))
    }

    /// "total_bytes" → "Total bytes".
    static func label(_ key: String) -> String {
        let words = key.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    static func text(_ value: JSONValue) -> String {
        switch value {
        case .string(let s): s
        case .int(let i): i.formatted()
        case .double(let d): d.formatted(.number.precision(.fractionLength(0...2)))
        case .bool(let b): b ? "Yes" : "No"
        case .array(let a): a.map(text).joined(separator: ", ")
        case .object(let o): o.keys.sorted().map { "\($0): \(text(o[$0]!))" }.joined(separator: ", ")
        case .null: "—"
        }
    }
}

/// `QLPreviewView`, which pages through documents, plays media and renders iWork, Office, fonts and more.
struct QuickLookView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url { view.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}
