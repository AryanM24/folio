import AppKit

/// Watches one folder by listing it every few seconds, for Space drives: FSEvents and
/// kqueue may stay silent on an FSKit or SMB mount. It reads metadata only (names, sizes,
/// modification dates), never file contents, looks at direct children only, and stops
/// looking while Folio isn't the active app.
nonisolated final class SpacePoller: @unchecked Sendable {
    /// A file's metadata, which is all a change is judged by.
    struct Entry: Equatable, Sendable {
        var size: Int64
        var modified: Date
    }

    /// Past this many entries a folder is left alone, so a huge folder is never walked repeatedly.
    static let maxEntries = 2000
    static let interval: TimeInterval = 5

    /// What changed between two listings. The first listing is a baseline, not a change.
    static func diff(old: [String: Entry]?, new: [String: Entry]) -> (changed: [String], removed: [String]) {
        guard let old else { return ([], []) }
        let changed = new.filter { old[$0.key] != $0.value }.map(\.key).sorted()
        let removed = old.keys.filter { new[$0] == nil }.sorted()
        return (changed, removed)
    }

    private let folder: URL
    private let queue = DispatchQueue(label: "app.folio.space-poll", qos: .utility)
    private var timer: (any DispatchSourceTimer)?
    private var last: [String: Entry]?
    private var busy = false

    /// `onChange` runs on the main actor with the new or modified files and any removed ones.
    init(_ folder: URL, onChange: @escaping @MainActor (_ changed: [URL], _ removed: [URL]) -> Void) {
        self.folder = folder
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: Self.interval)
        timer.setEventHandler { [weak self] in
            guard let self, !self.busy, DispatchQueue.main.sync(execute: { NSApplication.shared.isActive }) else { return }
            self.busy = true
            defer { self.busy = false }
            guard let now = Self.list(folder) else { return }
            let (changed, removed) = Self.diff(old: self.last, new: now)
            self.last = now
            guard !changed.isEmpty || !removed.isEmpty else { return }
            let urls = { (names: [String]) in names.map { folder.appending(path: $0) } }
            DispatchQueue.main.async { MainActor.assumeIsolated { onChange(urls(changed), urls(removed)) } }
        }
        self.timer = timer
        timer.resume()
    }

    private static func list(_ folder: URL) -> [String: Entry]? {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles), urls.count <= maxEntries
        else { return nil }
        var out: [String: Entry] = [:]
        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            out[url.lastPathComponent] = Entry(
                size: Int64(values?.fileSize ?? 0), modified: values?.contentModificationDate ?? .distantPast)
        }
        return out
    }

    func cancel() {
        timer?.cancel()
        timer = nil
    }

    deinit { timer?.cancel() }
}
