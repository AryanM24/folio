import FolioConvert
import FolioKit
import Foundation
import Observation

/// One row of the archive outline: a file, a link, or a folder (stored in the archive or implied by a path).
nonisolated struct ArchiveNode: Identifiable, Hashable, Sendable {
    /// The path inside the archive; folders have no trailing slash.
    let id: String
    let name: String
    let entry: LibArchive.Entry?
    /// `nil` for files, so the outline shows no disclosure triangle.
    var children: [ArchiveNode]?

    var isFolder: Bool { children != nil }

    /// Builds the outline from a flat listing. Folders come first, then names in Finder order.
    static func tree(_ entries: [LibArchive.Entry]) -> [ArchiveNode] {
        final class Builder {
            var entry: LibArchive.Entry?
            var isFolder = false
            var children: [String: Builder] = [:]
        }
        let root = Builder()
        for entry in entries {
            let parts = entry.path.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { continue }
            var node = root
            for (index, part) in parts.enumerated() {
                let child = node.children[part] ?? Builder()
                node.children[part] = child
                if index < parts.count - 1 { child.isFolder = true }
                node = child
            }
            node.entry = entry
            if entry.kind == .directory { node.isFolder = true }
        }
        func nodes(_ builder: Builder, prefix: String) -> [ArchiveNode] {
            builder.children.map { name, child in
                let path = prefix.isEmpty ? name : prefix + "/" + name
                return ArchiveNode(
                    id: path, name: name, entry: child.entry, children: child.isFolder ? nodes(child, prefix: path) : nil)
            }
            .sorted { a, b in
                a.isFolder != b.isFolder ? a.isFolder : a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
        return nodes(root, prefix: "")
    }
}

/// The archive window’s state. Listing and extracting run on a GCD thread through ``LibArchive``.
@Observable
final class ArchiveModel {
    let url: URL
    private(set) var listing: LibArchive.Listing?
    private(set) var nodes: [ArchiveNode] = []
    private(set) var failure: String?
    /// What is running, for the busy overlay.
    private(set) var busy: String?
    private(set) var lastExtracted: URL?
    /// Set when libarchive asks for a password; the sheet calls ``unlock(_:)``.
    var asksForPassword = false
    private var password: String?
    private var retry: (() -> Void)?
    /// Entries extracted for Quick Look and drags live here until the window closes.
    @ObservationIgnored private lazy var scratch = FileManager.default.temporaryDirectory
        .appending(path: "Folio Archive \(UUID().uuidString)")

    init(url: URL) { self.url = url }

    var title: String { url.lastPathComponent }

    func load() async {
        do {
            let (url, password) = (url, password)
            let listing = try await background { try LibArchive.list(url, password: password) }
            self.listing = listing
            nodes = ArchiveNode.tree(listing.entries)
            failure = nil
        } catch {
            handle(error) { [weak self] in Task { await self?.load() } }
        }
    }

    /// Extracts `paths` (everything when `nil`) into a new item inside `folder` (see ``LibArchive/extract(_:format:into:only:password:)``).
    func extract(_ paths: Set<String>?, into folder: URL) async {
        let (url, password) = (url, password)
        busy = "Extracting…"
        defer { busy = nil }
        do {
            lastExtracted = try await background { try LibArchive.extract(url, into: folder, only: paths, password: password) }
        } catch {
            handle(error) { [weak self] in Task { await self?.extract(paths, into: folder) } }
        }
    }

    /// The entry at `path`, extracted to a private temporary folder (for Quick Look).
    func temporaryCopy(of path: String) async -> URL? {
        do {
            return try await Self.temporaryCopy(of: path, from: url, password: password, in: scratch)
        } catch {
            handle(error) { [weak self] in Task { _ = await self?.temporaryCopy(of: path) } }
            return nil
        }
    }

    /// For drags, which ask from any thread: no model state is touched.
    nonisolated static func temporaryCopy(of path: String, from url: URL, password: String?, in scratch: URL) async throws -> URL {
        try await background {
            guard let safe = LibArchive.safePath(path) else {
                throw FolioError("Folio won't open an entry whose name points outside the archive.")
            }
            let folder = scratch.appending(path: UUID().uuidString)
            try LibArchive.extract(url, to: folder, only: [safe], password: password)
            let copy = folder.appending(path: safe)
            let root = folder.resolvingSymlinksInPath().path + "/"
            guard copy.resolvingSymlinksInPath().path.hasPrefix(root), FileManager.default.fileExists(atPath: copy.path) else {
                throw FolioError("Folio couldn't extract that entry.")
            }
            return copy
        }
    }

    /// What a drag needs, captured on the main actor.
    var dragContext: (url: URL, password: String?, scratch: URL) { (url, password, scratch) }

    func unlock(_ password: String) {
        self.password = password
        asksForPassword = false
        retry?()
        retry = nil
    }

    func cleanUp() { try? FileManager.default.removeItem(at: scratch) }

    private func handle(_ error: any Error, retry: @escaping () -> Void) {
        if let error = error as? ConvertError, error.code == .encrypted {
            self.retry = retry
            asksForPassword = true
            if password != nil { failure = "That password didn’t work." }
            return
        }
        failure = error.localizedDescription
    }
}

/// Runs blocking libarchive and file work on a GCD thread, off the Swift concurrency pool.
nonisolated func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
    }
}
