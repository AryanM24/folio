import AppKit
import FolioConvert
import FolioKit
import QuickLook
public import SwiftUI
import UniformTypeIdentifiers

/// The archive window: an outline of the entries with Quick Look, drag out, Extract all and Extract selected.
///
/// The archive stays on disk: the URL comes from the document configuration, entries are read with libarchive,
/// and nothing is ever written back into it.
public struct ArchiveView: View {
    let document: ArchiveDocument
    @Environment(\.documentConfiguration) private var configuration

    public init(document: ArchiveDocument) { self.document = document }

    public var body: some View {
        if let url = configuration?.fileURL {
            ArchiveBrowser(model: ArchiveModel(url: url)).id(url)
        } else {
            ContentUnavailableView(
                "Open an archive", systemImage: FileKind.archive.symbol,
                description: Text("Choose File › Open… to browse a zip, rar, 7z, tar or disk image."))
        }
    }
}

struct ArchiveBrowser: View {
    @State var model: ArchiveModel
    @State private var selection = Set<String>()
    @State private var previewURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            content
            StatusBar {
                if let listing = model.listing {
                    let files = listing.entries.count { $0.kind == .file }
                    Text("\(files) \(files == 1 ? "file" : "files") · \(Self.size(listing.totalSize))")
                    Text(listing.formatName)
                    if listing.isEncrypted { Label("Password-protected", systemImage: "lock").labelStyle(.titleAndIcon) }
                }
                if model.listing != nil, let failure = model.failure { Text(failure).foregroundStyle(Hero.danger) }
                Spacer()
                if let saved = model.lastExtracted {
                    Button("Extracted to “\(saved.lastPathComponent)” · Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([saved])
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Hero.accentSoftForeground)
                }
            }
        }
        .frame(minWidth: 560, minHeight: 360)
        .background(Hero.background)
        .overlay { if let busy = model.busy { BusyOverlay(LocalizedStringKey(busy)) } }
        .toolbar { toolbar }
        .quickLookPreview($previewURL)
        .sheet(isPresented: $model.asksForPassword) {
            PasswordSheet(name: model.title, message: model.failure) { model.unlock($0) }
        }
        .task { await model.load() }
        .onDisappear { model.cleanUp() }
    }

    @ViewBuilder private var content: some View {
        if model.listing == nil, let failure = model.failure, !model.asksForPassword {
            ContentUnavailableView("Can’t open this archive", systemImage: "exclamationmark.triangle", description: Text(failure))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.listing == nil {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.nodes.isEmpty {
            ContentUnavailableView("Empty archive", systemImage: FileKind.archive.symbol)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            table
        }
    }

    private var table: some View {
        Table(model.nodes, children: \.children, selection: $selection) {
            TableColumn("Name") { node in
                Label(node.name, systemImage: Self.symbol(node))
                    .lineLimit(1)
                    .onDrag { dragProvider(node) }
            }
            TableColumn("Size") { node in
                Text(node.entry?.size.map(Self.size) ?? "—").monospacedDigit().foregroundStyle(Hero.muted)
            }
            .width(min: 70, ideal: 90, max: 120)
            TableColumn("Modified") { node in
                Text(node.entry?.modified?.formatted(date: .abbreviated, time: .shortened) ?? "—").foregroundStyle(Hero.muted)
            }
            .width(min: 120, ideal: 160, max: 220)
        }
        .contextMenu(forSelectionType: String.self) { paths in
            if paths.count == 1, let path = paths.first, isFile(path) {
                Button("Quick Look") { quickLook(path) }
            }
            if !paths.isEmpty { Button("Extract…") { chooseFolder { folder in await model.extract(paths, into: folder) } } }
        } primaryAction: { paths in
            if paths.count == 1, let path = paths.first, isFile(path) { quickLook(path) }
        }
        .onKeyPress(.space) {
            guard selection.count == 1, let path = selection.first, isFile(path) else { return .ignored }
            quickLook(path)
            return .handled
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                if let path = selection.first { quickLook(path) }
            } label: {
                Label("Quick Look", systemImage: "eye")
            }
            .help("Quick Look the selected file (Space)")
            .disabled(selection.count != 1 || !selection.allSatisfy(isFile))
            Button {
                let paths = selection
                chooseFolder { folder in await model.extract(paths, into: folder) }
            } label: {
                Label("Extract selected", systemImage: "square.and.arrow.down.on.square")
            }
            .help("Extract the selected items into a folder")
            .disabled(selection.isEmpty)
            Button {
                chooseFolder { folder in await model.extract(nil, into: folder) }
            } label: {
                Label("Extract all", systemImage: "square.and.arrow.down")
            }
            .help("Extract everything into a new folder")
            .disabled(model.listing == nil)
        }
    }

    // MARK: Actions

    private func isFile(_ path: String) -> Bool {
        model.listing?.entries.contains { $0.path == path && $0.kind == .file } ?? false
    }

    private func quickLook(_ path: String) {
        Task { if let url = await model.temporaryCopy(of: path) { previewURL = url } }
    }

    /// Asks where to extract, starting in the archive’s folder.
    private func chooseFolder(_ then: @escaping (URL) async -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Extract"
        panel.message = "Folio makes a new folder named after the archive here."
        panel.directoryURL = model.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { await then(folder) }
    }

    /// The entry, extracted only when it is dropped somewhere.
    private func dragProvider(_ node: ArchiveNode) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = node.name
        let type = node.isFolder ? UTType.folder : UTType(filenameExtension: (node.name as NSString).pathExtension) ?? .data
        let (url, password, scratch) = model.dragContext
        let path = node.id
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
            Task {
                do {
                    completion(try await ArchiveModel.temporaryCopy(of: path, from: url, password: password, in: scratch), false, nil)
                } catch {
                    completion(nil, false, error)
                }
            }
            return nil
        }
        return provider
    }

    static func symbol(_ node: ArchiveNode) -> String {
        if node.isFolder { return "folder" }
        if node.entry?.kind == .symlink { return "arrowshape.turn.up.right" }
        if node.entry?.isEncrypted == true { return "lock.doc" }
        return "doc"
    }

    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

/// Asks for an archive’s password. Only the app asks: the CLI and MCP server never take one.
struct PasswordSheet: View {
    let name: String
    let message: String?
    let unlock: (String) -> Void
    @State private var password = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("“\(name)” is password-protected").font(.system(size: 15, weight: .semibold))
            Text(message ?? "Enter its password to open the files inside.").foregroundStyle(Hero.muted)
            SecureField("Password", text: $password).onSubmit(submit)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.hero(.tertiary)).keyboardShortcut(.cancelAction)
                Button("Unlock", action: submit).buttonStyle(.hero(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func submit() {
        guard !password.isEmpty else { return }
        unlock(password)
    }
}
