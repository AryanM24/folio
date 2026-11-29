import FolioKit
import Foundation
import UniformTypeIdentifiers

/// Media shared by every project: music beds, sound effects, overlays, logos, LUTs. It is a
/// plain folder, `~/Movies/Folio Assets/` (or the folder in `FOLIO_ASSETS_FOLDER`), so people
/// can drop files in with Finder; sub-folders are categories. Projects reference assets where
/// they are, like any other media, and never change them.
///
/// The folder is untrusted: names are resolved through symlinks and must stay inside it, links
/// are skipped, hidden files are ignored, and nothing is ever overwritten.
nonisolated struct AssetLibrary: Sendable {
    let root: URL

    struct Asset: Equatable, Sendable {
        /// Path inside the library: `Music/bed.m4a`. What `get_assets` and `import_asset` use.
        var name: String
        /// `video`, `audio`, `image` or `lut`.
        var kind: String
        var bytes: Int64
    }

    static let maxAssets = 5000
    static let maxDepth = 4

    static var shared: AssetLibrary {
        if let custom = ProcessInfo.processInfo.environment["FOLIO_ASSETS_FOLDER"], !custom.isEmpty {
            return AssetLibrary(root: URL(filePath: (custom as NSString).expandingTildeInPath))
        }
        let movies =
            FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Movies")
        return AssetLibrary(root: movies.appending(path: "Folio Assets"))
    }

    /// A path without a trailing slash (directory URLs keep theirs).
    static func plain(_ url: URL) -> String {
        var s = url.path(percentEncoded: false)
        while s.count > 1, s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// The folder, resolved through links.
    var resolvedRoot: URL { root.resolvingSymlinksInPath() }

    static func kind(of url: URL) -> String? {
        if url.pathExtension.lowercased() == "cube" { return "lut" }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .movie) { return "video" }
        if type.conforms(to: .audio) { return "audio" }
        if type.conforms(to: .image) { return "image" }
        return nil
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Assets matching `query` (in the name) and `kind`, by name.
    func list(query: String? = nil, kind: String? = nil) throws -> [Asset] {
        guard FileManager.default.fileExists(atPath: root.path(percentEncoded: false)) else { return [] }
        let base = resolvedRoot
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard
            let walker = FileManager.default.enumerator(
                at: base, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        var found: [Asset] = []
        while let url = walker.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isSymbolicLink != true, values?.isRegularFile == true, let k = Self.kind(of: url) else { continue }
            let name = relative(url, to: base)
            if let kind, k != kind { continue }
            if let query, !query.isEmpty, !name.localizedCaseInsensitiveContains(query) { continue }
            found.append(Asset(name: name, kind: k, bytes: Int64(values?.fileSize ?? 0)))
            if found.count >= Self.maxAssets { break }
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func relative(_ url: URL, to base: URL) -> String {
        let full = Self.plain(url.resolvingSymlinksInPath()), prefix = Self.plain(base) + "/"
        return full.hasPrefix(prefix) ? String(full.dropFirst(prefix.count)) : url.lastPathComponent
    }

    /// The file of the asset `name`: a real file inside the library, or an error.
    func resolve(_ name: String) throws -> URL {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !name.isEmpty, !name.hasPrefix("/"), parts.count <= Self.maxDepth + 1,
            parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") })
        else { throw FolioError("“\(name)” isn't an asset name. Names look like Music/bed.m4a; list them with get_assets.") }
        let url = resolvedRoot.appending(path: name)
        let real = url.resolvingSymlinksInPath()
        let prefix = Self.plain(resolvedRoot) + "/"
        guard Self.plain(real).hasPrefix(prefix), Self.plain(real) == Self.plain(url) else {
            throw FolioError("“\(name)” isn't inside the assets folder.")
        }
        guard (try? real.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, Self.kind(of: real) != nil else {
            throw FolioError("There's no asset “\(name)”.")
        }
        return real
    }

    /// A clean name for a file or category.
    static func clean(_ text: String) -> String {
        let bad: Set<Character> = ["/", ":", "\\", "\0"]
        return String(text.map { bad.contains($0) ? "-" : $0 }.prefix(120)).trimmingCharacters(in: .whitespaces)
    }

    /// Copies `file` into the library (in `category`, a folder path like "Music"), under `name`
    /// or its own name; a name already taken gets " 2", " 3"… Never replaces anything.
    @discardableResult
    func add(_ file: URL, as name: String? = nil, category: String? = nil) throws -> Asset {
        let source = file.resolvingSymlinksInPath()
        guard (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw FolioError("\(file.lastPathComponent) isn't a file.")
        }
        guard let kind = Self.kind(of: source) else {
            throw FolioError("\(file.lastPathComponent) isn't a video, sound, picture or .cube LUT, so it can't be an asset.")
        }
        try prepare()
        var folder = resolvedRoot
        let categories = (category ?? "").split(separator: "/").map { Self.clean(String($0)) }.filter { !$0.isEmpty && !$0.hasPrefix(".") }
        guard categories.count < Self.maxDepth else { throw FolioError("Categories go at most \(Self.maxDepth - 1) deep.") }
        // One level at a time, refusing links, so a planted symlink can't lead the copy outside the library.
        for part in categories {
            folder.append(path: part)
            let values = try? folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            if values?.isSymbolicLink == true { throw FolioError("The category folder \(part) is a link; Folio won't follow it.") }
            if values == nil || values?.isDirectory == nil {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            } else if values?.isDirectory != true {
                throw FolioError("\(part) in the assets folder isn't a folder.")
            }
        }
        let resolved = Self.plain(folder.resolvingSymlinksInPath()), base = Self.plain(resolvedRoot)
        guard resolved == base || resolved.hasPrefix(base + "/") else {
            throw FolioError("That category leaves the assets folder.")
        }
        var leaf = Self.clean(name ?? source.lastPathComponent)
        if leaf.isEmpty || leaf.hasPrefix(".") { leaf = source.lastPathComponent }
        if URL(filePath: leaf).pathExtension.isEmpty { leaf += "." + source.pathExtension }
        let stem = URL(filePath: leaf).deletingPathExtension().lastPathComponent, ext = URL(filePath: leaf).pathExtension
        var target = folder.appending(path: leaf)
        var n = 2
        while FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
            target = folder.appending(path: "\(stem) \(n).\(ext)")
            n += 1
        }
        try FileManager.default.copyItem(at: source, to: target)
        let bytes = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return Asset(name: relative(target, to: resolvedRoot), kind: kind, bytes: bytes)
    }

    /// Moves the asset to the Trash, so it can be put back.
    func remove(_ name: String) throws {
        try FileManager.default.trashItem(at: try resolve(name), resultingItemURL: nil)
    }
}
