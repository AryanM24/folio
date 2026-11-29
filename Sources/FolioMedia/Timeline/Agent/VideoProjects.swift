import FolioKit
public import Foundation

/// Finding projects. Every agent tool takes the project's path, so several projects can be open
/// in Folio's windows and edited by agents at once; this lists what a folder holds.
public nonisolated extension VideoAgent {
    /// The `.folio-video` files in `folder` and the folders under it (three levels), newest first,
    /// with their length and size in clips. Links and hidden files are skipped, and so are
    /// the history folders that sit beside projects.
    static func listProjects(in folder: URL, limit: Int = 100) throws -> Data {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey]
        guard
            let walker = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { throw FolioError("Can't read \(folder.path(percentEncoded: false)).") }
        var found: [(url: URL, modified: Date)] = []
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: Set(keys + [.isDirectoryKey]))
            // The enumerator doesn't follow links; a linked project is skipped as a file. Folders three deep aren't entered.
            if values?.isDirectory == true, walker.level >= 3 { walker.skipDescendants() }
            guard url.pathExtension == projectExtension, values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            found.append((url, values?.contentModificationDate ?? .distantPast))
        }
        found.sort { $0.modified > $1.modified }
        let iso = ISO8601DateFormatter()
        let rows: [[String: Any]] = found.prefix(limit).map { item in
            var row: [String: Any] = [
                "project": item.url.path(percentEncoded: false), "name": item.url.deletingPathExtension().lastPathComponent,
                "modified": iso.string(from: item.modified),
            ]
            if let p = try? load(item.url) {
                row["duration_s"] = p.duration.json
                row["clips"] = p.tracks.map(\.clips.count).reduce(0, +)
                row["tracks"] = p.tracks.count
            } else {
                row["unreadable"] = true
            }
            return row
        }
        return try encode(["folder": folder.path(percentEncoded: false), "projects": rows, "count": found.count])
    }
}
