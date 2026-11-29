import Foundation

/// A folder in the media bin. Folders are only for organising: sources keep their files
/// where they are.
nonisolated struct MediaFolder: Codable, Equatable, Sendable, Identifiable {
    var id = FolderID()
    var name: String
    /// `nil` for a top-level folder.
    var parent: FolderID?
}

/// Organising the project's media: folders, names, ratings and tags.
nonisolated extension Project {
    static let maxFolderDepth = 8

    var folders: [MediaFolder] { mediaFolders ?? [] }

    func folder(_ id: FolderID) -> MediaFolder? { folders.first { $0.id == id } }

    /// "Interviews/Day 1".
    func folderPath(_ id: FolderID?) -> String {
        var parts: [String] = []
        var cursor = id
        var guardCount = 0
        while let current = cursor, let f = folder(current), guardCount < 64 {
            parts.insert(f.name, at: 0)
            cursor = f.parent
            guardCount += 1
        }
        return parts.joined(separator: "/")
    }

    /// A folder by id or by path ("Interviews/Day 1", case-insensitive).
    func folder(matching text: String) -> FolderID? {
        if let uuid = UUID(uuidString: text), folder(FolderID(uuid)) != nil { return FolderID(uuid) }
        let wanted = text.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !wanted.isEmpty else { return nil }
        var parent: FolderID?
        for name in wanted {
            guard let hit = folders.first(where: { $0.parent == parent && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                return nil
            }
            parent = hit.id
        }
        return parent
    }

    /// `id` and every folder below it.
    func folderTree(_ id: FolderID) -> Set<FolderID> {
        var found: Set<FolderID> = [id]
        var grew = true
        while grew {
            grew = false
            for f in folders where f.parent.map(found.contains) == true && found.insert(f.id).inserted { grew = true }
        }
        return found
    }

    private func depth(of id: FolderID?) -> Int {
        var n = 0
        var cursor = id
        while let c = cursor, let f = folder(c), n < 64 {
            n += 1
            cursor = f.parent
        }
        return n
    }

    private func checkedName(_ raw: String, parent: FolderID?, excluding: FolderID? = nil) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, !name.contains("/") else {
            throw EditError.invalid("A folder name is 1 to 80 characters and has no “/”.")
        }
        if folders.contains(where: { $0.parent == parent && $0.id != excluding && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            throw EditError.invalid("There's already a folder called “\(name)” there.")
        }
        return name
    }

    @discardableResult
    mutating func addFolder(_ name: String, in parent: FolderID? = nil) throws -> FolderID {
        if let parent, folder(parent) == nil { throw EditError.invalid("That folder doesn't exist.") }
        guard depth(of: parent) < Self.maxFolderDepth else { throw EditError.invalid("Folders can go \(Self.maxFolderDepth) deep.") }
        let folder = MediaFolder(name: try checkedName(name, parent: parent), parent: parent)
        mediaFolders = folders + [folder]
        return folder.id
    }

    mutating func renameFolder(_ id: FolderID, to name: String) throws {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { throw EditError.invalid("That folder doesn't exist.") }
        let clean = try checkedName(name, parent: folders[i].parent, excluding: id)
        mediaFolders?[i].name = clean
    }

    mutating func moveFolder(_ id: FolderID, to parent: FolderID?) throws {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { throw EditError.invalid("That folder doesn't exist.") }
        if let parent {
            guard folder(parent) != nil else { throw EditError.invalid("That folder doesn't exist.") }
            guard !folderTree(id).contains(parent) else { throw EditError.invalid("A folder can't go inside itself.") }
        }
        guard depth(of: parent) + 1 < Self.maxFolderDepth + 1 else {
            throw EditError.invalid("Folders can go \(Self.maxFolderDepth) deep.")
        }
        _ = try checkedName(folders[i].name, parent: parent, excluding: id)
        mediaFolders?[i].parent = parent
    }

    /// Removes a folder; what it held (sources and folders) moves up into its parent.
    mutating func deleteFolder(_ id: FolderID) throws {
        guard let f = folder(id) else { throw EditError.invalid("That folder doesn't exist.") }
        for i in sources.indices where sources[i].folder == id { sources[i].folder = f.parent }
        var kept = folders.filter { $0.id != id }
        for i in kept.indices where kept[i].parent == id { kept[i].parent = f.parent }
        mediaFolders = kept.isEmpty ? nil : kept
    }

    mutating func moveSources(_ ids: [SourceID], to folder: FolderID?) throws {
        if let folder, self.folder(folder) == nil { throw EditError.invalid("That folder doesn't exist.") }
        for id in ids {
            guard let i = sources.firstIndex(where: { $0.id == id }) else { throw EditError.sourceNotFound }
            sources[i].folder = folder
        }
    }

    /// The name shown in the bin; the file isn't renamed.
    mutating func renameSource(_ id: SourceID, to name: String) throws {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 200 else { throw EditError.invalid("A name is 1 to 200 characters.") }
        guard let i = sources.firstIndex(where: { $0.id == id }) else { throw EditError.sourceNotFound }
        sources[i].name = clean
    }

    /// 1…5, or 0 / `nil` to clear.
    mutating func rateSource(_ id: SourceID, _ stars: Int?) throws {
        guard let i = sources.firstIndex(where: { $0.id == id }) else { throw EditError.sourceNotFound }
        guard stars == nil || (0...5).contains(stars!) else { throw EditError.invalid("A rating is 0 to 5 stars.") }
        sources[i].rating = (stars ?? 0) == 0 ? nil : stars
    }

    mutating func tagSource(_ id: SourceID, add: [String] = [], remove: [String] = []) throws {
        guard let i = sources.firstIndex(where: { $0.id == id }) else { throw EditError.sourceNotFound }
        let clean = { (t: String) in t.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        var tags = Set(sources[i].tags ?? [])
        for t in add.map(clean) where !t.isEmpty {
            guard t.count <= 40, tags.count < 50 else { throw EditError.invalid("Tags are up to 40 characters, 50 to a clip.") }
            tags.insert(t)
        }
        tags.subtract(remove.map(clean))
        sources[i].tags = tags.isEmpty ? nil : tags.sorted()
    }
}
