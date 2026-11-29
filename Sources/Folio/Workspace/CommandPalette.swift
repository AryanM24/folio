import FolioConvert
import FolioKit
import SwiftUI
import UniformTypeIdentifiers

/// ⌘K: one search box over everything in Folio. Files you've used, files anywhere on this
/// Mac (by Spotlight, as you type), actions, every tool, every setting and your folders.
/// Arrow keys move, Return runs, Esc closes.
///
/// Speed: everything except the Spotlight part is built once when the menu opens and then
/// only filtered per keystroke, so typing never touches the disk or rebuilds the index.
struct CommandPalette: View {
    @Bindable var model: WorkspaceModel
    @State private var query = ""
    @State private var index = 0
    @State private var entries: [Entry] = []
    @State private var disk = DiskSearch()
    @FocusState private var focused: Bool

    struct Entry: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let section: Section
        var shortcut: String?
        /// Extra words that find this entry ("font" finds Text & Code settings).
        var keywords = ""
        let run: () -> Void
    }

    /// Display order when nothing is typed; with a query, sections sort by their best match.
    enum Section: String, CaseIterable {
        case files = "Files", onThisMac = "On this Mac", actions = "Actions", go = "Go to", tools = "Tools"
        case convert = "Convert", settings = "Settings"
    }

    var body: some View {
        let results = self.results
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15))
                        .foregroundStyle(Hero.muted)
                    TextField("Search files, actions, tools and settings", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($focused)
                        .onKeyPress(.downArrow) { step(1, count: results.count) }
                        .onKeyPress(.upArrow) { step(-1, count: results.count) }
                        .onKeyPress(.return) {
                            run(results)
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            close()
                            return .handled
                        }
                        .onChange(of: query) {
                            index = 0
                            disk.search(query)
                        }
                        .accessibilityLabel("Search everything")
                    if disk.isSearching {
                        ProgressView().controlSize(.small).accessibilityLabel("Searching this Mac")
                    }
                    HeroKbd("esc")
                }
                .padding(.horizontal, 16)
                .frame(height: 52)
                Rectangle().fill(Hero.separator).frame(height: 1)
                if results.isEmpty {
                    Text(disk.isSearching ? "Searching…" : "Nothing matches “\(query)”.")
                        .font(.system(size: 13))
                        .foregroundStyle(Hero.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 1) {
                                ForEach(Array(results.enumerated()), id: \.element.id) { offset, entry in
                                    if offset == 0 || results[offset - 1].section != entry.section {
                                        Text(entry.section.rawValue)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(Hero.muted)
                                            .padding(.horizontal, 10)
                                            .padding(.top, offset == 0 ? 4 : 10)
                                            .padding(.bottom, 4)
                                            .accessibilityAddTraits(.isHeader)
                                    }
                                    row(entry, selected: offset == index)
                                        .id(entry.id)
                                        .onTapGesture {
                                            index = offset
                                            run(results)
                                        }
                                }
                            }
                            .padding(8)
                        }
                        .frame(maxHeight: 420)
                        .fixedSize(horizontal: false, vertical: true)
                        .onChange(of: index) { proxy.scrollTo(results[min(index, results.count - 1)].id) }
                    }
                }
                Rectangle().fill(Hero.separator).frame(height: 1)
                HStack(spacing: 14) {
                    hint("↑↓", "to move")
                    hint("↩", "to open")
                    Spacer()
                    hint("⌘K", "to toggle")
                }
                .padding(.horizontal, 16)
                .frame(height: 36)
            }
            .frame(width: 640)
            .heroOverlay(cornerRadius: Hero.Radius.xxxl)
            .padding(.top, 88)
        }
        .onAppear {
            entries = buildIndex()
            query = model.paletteQuery
            model.paletteQuery = ""
            focused = true
        }
        .onDisappear { disk.stop() }
        .onExitCommand(perform: close)
        .accessibilityAddTraits(.isModal)
    }

    private func row(_ entry: Entry, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: entry.symbol)
                .font(.system(size: 13))
                .foregroundStyle(selected ? Hero.foreground : Hero.muted)
                .frame(width: 20)
            Text(entry.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Hero.foreground)
                .lineLimit(1)
                .layoutPriority(1)
            Text(entry.subtitle)
                .font(.system(size: 12))
                .foregroundStyle(Hero.muted)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 8)
            if let shortcut = entry.shortcut {
                Text(shortcut).font(.system(size: 12)).foregroundStyle(Hero.muted)
            } else if selected {
                Image(systemName: "return").font(.system(size: 11)).foregroundStyle(Hero.muted)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(selected ? Hero.default : .clear, in: .rect(cornerRadius: Hero.Radius.lg))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    private func hint(_ keys: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Text(keys).font(.system(size: 11, weight: .medium)).foregroundStyle(Hero.foreground.opacity(0.7))
            Text(text).font(.system(size: 11)).foregroundStyle(Hero.muted)
        }
    }

    private func step(_ delta: Int, count: Int) -> KeyPress.Result {
        guard count > 0 else { return .handled }
        index = (index + delta + count) % count
        return .handled
    }

    private func run(_ results: [Entry]) {
        guard results.indices.contains(index) else { return }
        let entry = results[index]
        close()
        entry.run()
    }

    private func close() { model.showsPalette = false }

    // MARK: Results

    private var results: [Entry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            let suggested: Set<Section> = [.files, .go, .actions]
            return entries.filter { suggested.contains($0.section) }.prefixing(.files, 6)
        }
        let known = Set(entries.map(\.id))
        let found = disk.results.filter { !known.contains("file:" + $0.path(percentEncoded: false)) }.map(diskEntry)
        let scored = (entries + found + filterEntry(q)).compactMap { entry in Self.score(q, entry).map { (entry, $0) } }
        // Each section keeps its own best few; sections then sort by their best match.
        let limits: [Section: Int] = [.files: 6, .onThisMac: 8, .tools: 6, .settings: 5]
        let groups = Dictionary(grouping: scored, by: { $0.0.section }).mapValues { group in
            Array(group.sorted { $0.1 > $1.1 }.prefix(limits[group[0].0.section] ?? 6))
        }
        return groups.values.sorted { ($0.first?.1 ?? 0) > ($1.first?.1 ?? 0) }.flatMap { $0.map(\.0) }
    }

    /// The title's fuzzy score, or a weaker hit when the query is in the keywords or subtitle.
    static func score(_ query: String, _ entry: Entry) -> Int? {
        if let score = FuzzyMatch.score(query, in: entry.title) { return score }
        if entry.keywords.localizedCaseInsensitiveContains(query) || entry.subtitle.localizedCaseInsensitiveContains(query) {
            return 20
        }
        return nil
    }

    /// "Filter this folder for …", for the views that list files.
    private func filterEntry(_ q: String) -> [Entry] {
        guard model.destination != .tools, !model.destination.isSettings else { return [] }
        return [
            Entry(
                id: "filter", title: "Filter \(model.title) for “\(q)”", subtitle: "Show only matching files here",
                symbol: "line.3.horizontal.decrease", section: .actions, keywords: q
            ) { model.query = q }
        ]
    }

    private func diskEntry(_ url: URL) -> Entry {
        // Named from the extension alone, so listing results never touches the disk.
        let kind = UTType(filenameExtension: url.pathExtension).flatMap(FileKind.kind(for:))
        return Entry(
            id: "disk:" + url.path(percentEncoded: false), title: url.lastPathComponent,
            subtitle: (url.deletingLastPathComponent().path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath,
            symbol: url.pathExtension.isEmpty ? "folder" : kind?.symbol ?? "doc", section: .onThisMac
        ) { [model] in
            var isFolder: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder)
            if isFolder.boolValue, url.pathExtension.isEmpty { model.go(.folder(url)) } else { model.openFile(url) }
        }
    }

    // MARK: Index, built once per opening

    private func buildIndex() -> [Entry] {
        fileEntries + goEntries + actionEntries + convertEntries
            + ToolCatalog.all.map { tool in
                Entry(
                    id: "tool:" + tool.id, title: tool.title, subtitle: tool.subtitle, symbol: tool.symbol, section: .tools,
                    keywords: tool.inputTypes.compactMap(\.preferredFilenameExtension).joined(separator: " ")
                ) { ToolRunner.shared.start(tool) }
            } + settingsEntries
    }

    private var fileEntries: [Entry] {
        var seen = Set<URL>()
        let items = (model.recent + model.favorites + model.folderItems).filter { seen.insert($0.url).inserted }
        return items.map { item in
            Entry(
                id: "file:" + item.url.path(percentEncoded: false), title: item.name,
                subtitle: model.displayName(item.url.deletingLastPathComponent()),
                symbol: item.isFolder ? "folder" : item.kind?.symbol ?? "doc", section: .files
            ) { [model] in model.open([item]) }
        }
    }

    private var goEntries: [Entry] {
        var out = [
            Entry(id: "go:home", title: "Home", subtitle: "", symbol: "house", section: .go, shortcut: "⇧⌘H") { [model] in model.go(.home)
            },
            Entry(id: "go:recent", title: "Recent", subtitle: "", symbol: "clock", section: .go, shortcut: "⇧⌘F") { [model] in
                model.go(.recent)
            },
            Entry(id: "go:favorites", title: "Favorites", subtitle: "", symbol: "star", section: .go, shortcut: "⇧⌘I") { [model] in
                model.go(.favorites)
            },
            Entry(
                id: "go:library", title: "Library", subtitle: "", symbol: "books.vertical", section: .go,
                shortcut: "⇧⌘L"
            ) { [model] in model.goToLibrary() },
            Entry(id: "go:tools", title: "Tools", subtitle: "", symbol: "wrench.and.screwdriver", section: .go, shortcut: "⇧⌘T") {
                [model] in model.go(.tools)
            },
            Entry(id: "go:settings", title: "Settings", subtitle: "", symbol: "gearshape", section: .go, shortcut: "⌘,") { [model] in
                model.openSettings()
            },
        ]
        out += model.locations.map { url in
            Entry(
                id: "folder:" + url.path(percentEncoded: false), title: model.displayName(url),
                subtitle: (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath, symbol: "folder", section: .go
            ) { [model] in model.go(.folder(url)) }
        }
        out += model.spaceDrives.map { drive in
            Entry(
                id: "space:" + drive.url.path(percentEncoded: false), title: "Go to \(drive.name)", subtitle: "Space drive",
                symbol: "externaldrive.badge.icloud", section: .go, keywords: "space cloud drive"
            ) { [model] in model.go(.folder(drive.url)) }
        }
        return out
    }

    private var actionEntries: [Entry] {
        var out: [Entry] = NewFile.allCases.map { kind in
            Entry(
                id: "new:" + kind.rawValue, title: "New \(kind.title)", subtitle: kind.subtitle, symbol: kind.kind.symbol,
                section: .actions,
                keywords: "create blank"
            ) { [model] in model.create(kind) }
        }
        out += [
            Entry(id: "open", title: "Open…", subtitle: "Any file", symbol: "folder", section: .actions, shortcut: "⌘O") { [model] in
                model.showOpenPanel()
            },
            Entry(
                id: "location", title: "Add Location…", subtitle: "Show a folder in the sidebar", symbol: "folder.badge.plus",
                section: .actions
            ) { [model] in model.addLocationWithPanel() },
            Entry(
                id: "view", title: model.viewMode == .grid ? "Show as List" : "Show as Grid", subtitle: "",
                symbol: model.viewMode == .grid ? "list.bullet" : "square.grid.2x2", section: .actions, keywords: "view layout"
            ) { [model] in model.viewMode = model.viewMode == .grid ? .list : .grid },
            Entry(
                id: "updates", title: "Check for Updates…", subtitle: "Folio \(Updater.shared.current)", symbol: "arrow.down.circle",
                section: .actions, keywords: "version upgrade new"
            ) { Updater.shared.checkNow() },
        ]
        return out
    }

    /// Every pane, plus the individual settings people look for by name.
    private var settingsEntries: [Entry] {
        let panes = SettingsPane.allCases.map { pane in
            Entry(
                id: "settings:" + pane.rawValue, title: "\(pane.title) Settings", subtitle: pane.summary, symbol: pane.symbol,
                section: .settings, keywords: pane.keywords
            ) { [model] in model.openSettings(pane) }
        }
        let items: [(String, SettingsPane, String)] = [
            ("Open the workspace at launch", .general, "startup login"),
            ("Library folder", .general, "where new files save location"),
            ("Show files as grid or list", .general, "view"),
            ("Font size", .editor, "text code bigger smaller zoom"),
            ("Tab width", .editor, "indent spaces"),
            ("Wrap lines", .editor, "soft wrap long lines"),
            ("Show line numbers", .editor, "gutter"),
            ("Optimize copied images", .automations, "clipboard compress shrink auto"),
            ("Optimize new screenshots", .automations, "screenshot compress shrink auto"),
            ("Clipboard hotkey", .automations, "shortcut keyboard global"),
            ("Folder rules", .automations, "watch downloads automate new rule"),
            ("Connect Claude Code and other agents", .agents, "mcp ai cursor codex"),
            ("Install the folio command", .agents, "terminal cli command line"),
            ("Turn on generative AI", .generative, "cloud api key fal replicate elevenlabs opt in"),
            ("Update automatically", .about, "updates auto install"),
        ]
        return panes
            + items.map { title, pane, keywords in
                Entry(
                    id: "setting:" + title, title: title, subtitle: pane.title, symbol: pane.symbol, section: .settings,
                    keywords: keywords
                ) { [model] in model.openSettings(pane) }
            }
    }
}

extension CommandPalette {
    /// Convert the selection (or files you pick), the clipboard, and the shelf's way back.
    fileprivate var convertEntries: [Entry] {
        let files = model.selectedItems.filter { !$0.isFolder }.map(\.url)
        var out: [Entry] = []
        if !files.isEmpty {
            out.append(
                Entry(
                    id: "convert:selection", title: "Convert selection to…",
                    subtitle: files.count == 1 ? files[0].lastPathComponent : "\(files.count) files", symbol: "arrow.triangle.2.circlepath",
                    section: .actions, shortcut: "⇧⌘C"
                ) { ConvertFlow.present(files) })
        }
        out += [Format.pdf, .png, .jpeg, .heic, .webp, .mp4, .mp3, .gif].map { format in
            Entry(
                id: "convert:\(format.rawValue)", title: "Convert to \(format.chipLabel)…",
                subtitle: files.isEmpty ? "Choose files" : "Selection", symbol: "arrow.triangle.2.circlepath", section: .convert,
                keywords: "export save as change format"
            ) { ConvertFlow.present(files, preferring: format) }
        }
        let destination = model.displayName(ConvertFlow.clipboardDestination)
        out += [Format.png, .jpeg, .heic].map { format in
            Entry(
                id: "clipboard:\(format.rawValue)", title: "Convert clipboard image to \(format.chipLabel)",
                subtitle: "Saves to \(destination)", symbol: "doc.on.clipboard", section: .convert, keywords: "paste"
            ) { ConvertFlow.convertClipboard(to: format) }
        }
        if !ShelfController.isEnabled {
            out.append(
                Entry(
                    id: "shelf:show", title: "Show Drop Shelf in menu bar", subtitle: "Drop files on the menu bar to convert",
                    symbol: "menubar.arrow.up.rectangle", section: .convert
                ) { ShelfController.isEnabled = true })
        }
        return out
    }
}

extension Array where Element == CommandPalette.Entry {
    /// Keeps at most `limit` entries of `section`, and everything else.
    fileprivate func prefixing(_ section: CommandPalette.Section, _ limit: Int) -> [Element] {
        var kept = 0
        return filter { entry in
            guard entry.section == section else { return true }
            kept += 1
            return kept <= limit
        }
    }
}

/// Files and folders anywhere in your home folder whose names contain the query, from
/// Spotlight. Starts 120 ms after the last keystroke, and a new query cancels the old one,
/// so typing quickly runs one search, not one per letter.
@Observable
final class DiskSearch {
    private(set) var results: [URL] = []
    private(set) var isSearching = false
    @ObservationIgnored private var spotlight: SpotlightSearch?
    @ObservationIgnored private var pending: Task<Void, Never>?

    func search(_ text: String) {
        pending?.cancel()
        spotlight?.stop()
        spotlight = nil
        let q = text.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else {
            results = []
            isSearching = false
            return
        }
        isSearching = true
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            // Spotlight's own wildcards are * and ?; escape them so they match literally.
            let literal = q.replacingOccurrences(of: "*", with: "\\*").replacingOccurrences(of: "?", with: "\\?")
            let predicate = NSPredicate(format: "%K LIKE[cd] %@", NSMetadataItemFSNameKey, "*\(literal)*")
            let search = SpotlightSearch(predicate: predicate, scopes: [NSMetadataQueryUserHomeScope], limit: 60) { [weak self] found in
                self?.results = found.map(\.url).filter { !SpotlightSearch.isNoise($0) }
                self?.isSearching = false
            }
            spotlight = search
            search.start()
        }
    }

    func stop() {
        pending?.cancel()
        spotlight?.stop()
        spotlight = nil
    }
}
