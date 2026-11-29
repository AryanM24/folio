import FolioKit
import Foundation

/// Bringing a shared asset into a project.
nonisolated extension VideoOps {
    /// Where assets live; tests point it at a temporary folder.
    @TaskLocal static var assetLibraryOverride: AssetLibrary?
    static var assetLibrary: AssetLibrary { assetLibraryOverride ?? .shared }

    static let assetOps: [String: OpHandler] = [
        "import_asset": OpHandler(keys: ["asset", "folder", "tags"]) { a, p, context in
            let name = try a.requiredString("asset")
            let url = try assetLibrary.resolve(name)
            // The library is read like any other media: the caller's path rules apply.
            let checked = try context.check(url.path(percentEncoded: false), false)
            let id = try await addSource(checked.path(percentEncoded: false), to: &p, context: context)
            if let folder = try ensureFolder(try a.string("folder") ?? "Assets", in: &p) { try p.moveSources([id], to: folder) }
            if let tags = try a.array("tags") { try p.tagSource(id, add: tags.compactMap { $0 as? String }) }
            return ["source": id.description, "name": p.source(id)?.name ?? name]
        }
    ]
}
