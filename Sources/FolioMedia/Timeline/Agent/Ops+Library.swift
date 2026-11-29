import FolioKit
import Foundation
import UniformTypeIdentifiers

/// The media bin: bringing files in (singly or a whole folder), folders, names, ratings, tags.
nonisolated extension VideoOps {
    static let maxImport = 500

    /// The folder at `path` ("A/B"), made (with its parents) when missing; `nil` for the top level.
    static func ensureFolder(_ path: String?, in p: inout Project) throws -> FolderID? {
        guard let path, !path.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var parent: FolderID?
        for name in path.split(separator: "/").map({ $0.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty {
            if let hit = p.folders.first(where: { $0.parent == parent && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                parent = hit.id
            } else {
                parent = try p.addFolder(name, in: parent)
            }
        }
        return parent
    }

    private static func folderRef(_ value: Any?, in p: Project, _ a: AgentArgs, key: String) throws -> FolderID? {
        if value == nil || value is NSNull { return nil }
        guard let text = value as? String else { throw a.fail("“\(key)” is a folder id or path like \"Interviews/Day 1\".") }
        if text.isEmpty { return nil }
        guard let id = p.folder(matching: text) else {
            throw a.fail("No folder “\(text)”. Folders: \(p.folders.map { p.folderPath($0.id) }.sorted().joined(separator: ", ")).")
        }
        return id
    }

    private static func sourceRefs(_ a: AgentArgs, in p: Project) throws -> [SourceID] {
        if a.has("source") { return [try sourceRef(a.values["source"] as Any, in: p)] }
        guard let list = try a.array("sources"), !list.isEmpty else { throw a.fail("Give “source” or “sources” (ids or names).") }
        return try list.map { try sourceRef($0, in: p) }
    }

    /// Media files in `url` (a file, or a folder searched without following links), at most `limit`.
    static func mediaFiles(at url: URL, limit: Int) throws -> [URL] {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) else {
            throw FolioError("No file at \(url.path(percentEncoded: false)).")
        }
        guard isDirectory.boolValue else { return [url] }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        let walker = fm.enumerator(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var found: [URL] = []
        while let item = walker?.nextObject() as? URL {
            let values = try? item.resourceValues(forKeys: Set(keys))
            // Links could point anywhere: only real files inside the folder are imported.
            guard values?.isSymbolicLink != true, values?.isRegularFile == true,
                let type = UTType(filenameExtension: item.pathExtension),
                type.conforms(to: .movie) || type.conforms(to: .audio) || type.conforms(to: .image)
            else { continue }
            found.append(item)
            if found.count > limit { throw FolioError("More than \(limit) media files in that folder: import a smaller one.") }
        }
        return found.sorted { $0.path < $1.path }
    }

    static let libraryOps: [String: OpHandler] = [
        "import_media": OpHandler(keys: ["paths", "folder", "tags"]) { a, p, context in
            guard let paths = try a.array("paths"), !paths.isEmpty else { throw a.fail("“paths” is a list of files or folders.") }
            let tags = try (a.array("tags") ?? []).map { value -> String in
                guard let s = value as? String else { throw a.fail("“tags” is a list of words.") }
                return s
            }
            var urls: [URL] = []
            var named: String?
            for value in paths {
                guard let path = value as? String else { throw a.fail("“paths” must be strings.") }
                let url = try context.check(path, false)
                urls += try mediaFiles(at: url, limit: maxImport)
                if paths.count == 1, url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    named = url.lastPathComponent
                }
            }
            guard urls.count <= maxImport else { throw a.fail("At most \(maxImport) files at a time.") }
            // A folder imported on its own lands in a bin folder of the same name.
            let folder = try ensureFolder(try a.string("folder") ?? named, in: &p)
            var added: [String] = []
            var skipped: [[String: String]] = []
            for url in urls {
                do {
                    let before = p.sources.count
                    let id = try await addSource(url.path(percentEncoded: false), to: &p, context: context)
                    if folder != nil, a.has("folder") || p.sources.count > before { try p.moveSources([id], to: folder) }
                    if !tags.isEmpty { try p.tagSource(id, add: tags) }
                    added.append(id.description)
                } catch {
                    skipped.append(["path": url.path(percentEncoded: false), "error": error.localizedDescription])
                }
                context.progress?(Double(added.count + skipped.count) / Double(max(1, urls.count)), "importing")
            }
            guard !added.isEmpty else { throw a.fail("Nothing could be imported: \(skipped.first?["error"] ?? "no media files found").") }
            var result: [String: Any] = ["sources": added]
            if let folder { result["folder"] = p.folderPath(folder) }
            if !skipped.isEmpty { result["skipped"] = skipped }
            return result
        },
        "organize_media": OpHandler(keys: ["action", "name", "folder", "parent", "to", "source", "sources", "tags", "rating"]) { a, p, _ in
            let action = try a.requiredString("action")
            var result: [String: Any] = [:]
            switch action {
            case "create_folder":
                let parent = try folderRef(a.values["parent"], in: p, a, key: "parent")
                result["folder"] = try p.addFolder(try a.requiredString("name"), in: parent).description
            case "rename_folder":
                guard let id = try folderRef(a.values["folder"], in: p, a, key: "folder") else { throw a.fail("“folder” is required.") }
                try p.renameFolder(id, to: try a.requiredString("name"))
            case "move_folder":
                guard let id = try folderRef(a.values["folder"], in: p, a, key: "folder") else { throw a.fail("“folder” is required.") }
                try p.moveFolder(id, to: try folderRef(a.values["to"], in: p, a, key: "to"))
            case "delete_folder":
                guard let id = try folderRef(a.values["folder"], in: p, a, key: "folder") else { throw a.fail("“folder” is required.") }
                try p.deleteFolder(id)
            case "move":
                let ids = try sourceRefs(a, in: p)
                try p.moveSources(ids, to: try folderRef(a.values["to"], in: p, a, key: "to"))
                result["moved"] = ids.count
            case "rename":
                let ids = try sourceRefs(a, in: p)
                guard ids.count == 1 else { throw a.fail("“rename” takes one source.") }
                try p.renameSource(ids[0], to: try a.requiredString("name"))
            case "tag", "untag":
                let ids = try sourceRefs(a, in: p)
                let tags = try (a.array("tags") ?? []).map { value -> String in
                    guard let s = value as? String else { throw a.fail("“tags” is a list of words.") }
                    return s
                }
                guard !tags.isEmpty else { throw a.fail("“tags” is required.") }
                for id in ids { try p.tagSource(id, add: action == "tag" ? tags : [], remove: action == "untag" ? tags : []) }
            case "rate":
                guard let stars = try a.int("rating") else { throw a.fail("“rating” is 0 to 5.") }
                for id in try sourceRefs(a, in: p) { try p.rateSource(id, stars) }
            default:
                throw a.fail(
                    "“action” is create_folder, rename_folder, move_folder, delete_folder, move, rename, tag, untag or rate.")
            }
            result["folders"] = p.folders.map { ["id": $0.id.description, "path": p.folderPath($0.id)] }
            return result
        },
    ]
}
