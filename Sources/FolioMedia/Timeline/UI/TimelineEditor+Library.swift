import AppKit
import FolioKit
import Foundation

/// One stretch of footage the bin's search found.
struct FootageHit: Identifiable, Equatable {
    let id = UUID()
    var source: SourceID?
    var name: String
    var path: String
    var start: Double
    var end: Double
    var kind: String
    var why: [String]
}

/// The media bin: folders, names, ratings, tags, footage search, and the shared assets.
extension TimelineEditor {
    // MARK: Showing the bin

    /// The sources in the open folder (and below it) whose name or tags match the filter.
    var visibleSources: [MediaSource] {
        let scope = binFolder.map(project.folderTree)
        let words = binQuery.lowercased().split(separator: " ").map(String.init)
        return project.sources.filter { source in
            if let scope, !(source.folder.map(scope.contains) ?? false) { return false }
            let haystack = ([source.name] + (source.tags ?? [])).joined(separator: " ").lowercased()
            return words.allSatisfy(haystack.contains)
        }
    }

    /// Folders in display order with their depth: each folder's children right below it.
    var folderRows: [(folder: MediaFolder, depth: Int)] {
        var rows: [(MediaFolder, Int)] = []
        func add(_ parent: FolderID?, _ depth: Int) {
            for f in project.folders.filter({ $0.parent == parent }).sorted(by: {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }) {
                rows.append((f, depth))
                if depth < Project.maxFolderDepth { add(f.id, depth + 1) }
            }
        }
        add(nil, 0)
        return rows
    }

    // MARK: Folders and details

    private func ask(_ title: String, _ button: String, text: String = "") -> String? {
        let field = NSTextField(string: text)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        let alert = NSAlert()
        alert.messageText = title
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    func newFolder() {
        guard let name = ask("New Folder", "Create") else { return }
        let parent = binFolder
        perform("New Folder") { try $0.addFolder(name, in: parent) }
    }

    func rename(folder id: FolderID) {
        guard let current = project.folder(id), let name = ask("Rename Folder", "Rename", text: current.name) else { return }
        perform("Rename Folder") { try $0.renameFolder(id, to: name) }
    }

    func delete(folder id: FolderID) {
        perform("Delete Folder") { try $0.deleteFolder(id) }
        if let open = binFolder, project.folder(open) == nil { binFolder = nil }
    }

    func move(_ ids: [SourceID], to folder: FolderID?) {
        guard ids.isEmpty == false else { return }
        perform(ids.count == 1 ? "Move Clip to Folder" : "Move Clips to Folder") { try $0.moveSources(ids, to: folder) }
    }

    func promptRename(source id: SourceID) {
        guard let current = project.source(id), let name = ask("Rename", "Rename", text: current.name) else { return }
        perform("Rename Media") { try $0.renameSource(id, to: name) }
    }

    func rate(_ id: SourceID, _ stars: Int) { perform("Rate Media") { try $0.rateSource(id, stars) } }

    func promptTag(_ id: SourceID) {
        guard let tag = ask("Add Tag", "Add") else { return }
        perform("Tag Media") { try $0.tagSource(id, add: [tag]) }
    }

    func removeTag(_ tag: String, from id: SourceID) { perform("Remove Tag") { try $0.tagSource(id, remove: [tag]) } }

    // MARK: Footage search

    /// Looks for the words in `binQuery` on screen, in pictures' text and in what was said (transcripts that exist).
    func searchFootage() {
        let query = binQuery.trimmingCharacters(in: .whitespaces)
        guard query.isEmpty == false else { footageHits = []; return }
        let snapshot = project
        var object: [String: Any] = ["query": query, "limit": 30]
        if let folder = binFolder { object["folder"] = snapshot.folderPath(folder) }
        let request = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        runActivity("Searching footage") { progress in
            let data = try await VideoAgent.searchMedia(
                in: snapshot, request: request, check: { path, _ in URL(filePath: path) }, progress: { f, _ in progress(f) })
            let rows = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["results"] as? [[String: Any]] ?? []
            let hits = rows.compactMap { r -> FootageHit? in
                guard let name = r["name"] as? String, let path = r["path"] as? String, let a = r["start_s"] as? Double,
                    let b = r["end_s"] as? Double
                else { return nil }
                return FootageHit(
                    source: (r["source"] as? String).flatMap(UUID.init(uuidString:)).map { SourceID($0) }, name: name, path: path, start: a,
                    end: b, kind: r["kind"] as? String ?? "", why: r["matched"] as? [String] ?? [])
            }
            self.footageHits = hits
        }
    }

    /// Puts the found stretch on the timeline at the playhead.
    func insert(_ hit: FootageHit) {
        guard let id = hit.source, let source = project.source(id) else { return NSSound.beep() }
        let at = playhead
        let range = TimeRange(start: Time(seconds: hit.start), end: Time(seconds: hit.end))
        perform("Insert Found Clip") { p in
            let clip = Clip(source: source, range: range, frameRate: p.frameRate)
            _ = try p.insert([clip], at: at, track: try Self.laneID(for: source, in: &p))
        }
    }

    // MARK: Shared assets

    func refreshAssets() { assets = (try? AssetLibrary.shared.list()) ?? [] }

    func addAssets() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.movie, .audio, .image]
        panel.prompt = "Add to Assets"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            do { try AssetLibrary.shared.add(url) } catch { report(error, title: "Couldn’t add “\(url.lastPathComponent)”") }
        }
        refreshAssets()
    }

    func importAsset(_ asset: AssetLibrary.Asset) {
        do {
            let url = try AssetLibrary.shared.resolve(asset.name)
            Task { await importMedia([url], append: false) }
        } catch {
            report(error, title: "Couldn’t use “\(asset.name)”")
        }
    }

    func removeAsset(_ asset: AssetLibrary.Asset) {
        do { try AssetLibrary.shared.remove(asset.name) } catch { report(error, title: "Couldn’t remove “\(asset.name)”") }
        refreshAssets()
    }

    func revealAssets() {
        try? AssetLibrary.shared.prepare()
        NSWorkspace.shared.activateFileViewerSelecting([AssetLibrary.shared.root])
    }
}
