import AppKit
import FolioKit
import QuickLookThumbnailing

/// Whether a thumbnail may be generated. Local files always may. A Space drive streams
/// whatever an app reads, so a thumbnail downloads the file: Space files get a small budget
/// per folder visit and a size cap, and bigger or later ones keep their kind icon.
nonisolated enum ThumbnailPolicy {
    /// Thumbnails generated per Space folder visit.
    static let spaceBudget = 24
    /// Largest Space file that gets a thumbnail (it is downloaded to make one).
    static let spaceMaxBytes: Int64 = 20 << 20

    static func allows(onSpace: Bool, size: Int64?, madeInFolder: Int) -> Bool {
        guard onSpace else { return true }
        return madeInFolder < spaceBudget && (size ?? 0) <= spaceMaxBytes
    }
}

/// Quick Look thumbnails for file cards, cached in memory for the session.
///
/// Cards ask for their thumbnail in `.task` as they scroll into view, so nothing is
/// generated for files nobody looks at, and generation runs in Quick Look's own
/// processes, never on the main thread. The cache key includes the modification date,
/// so an edited file gets a fresh thumbnail. On Space, see `ThumbnailPolicy`.
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private let cache = NSCache<NSString, NSImage>()
    /// Space thumbnails made per folder path since the folder was last opened.
    private var madeInFolder: [String: Int] = [:]

    init() { cache.countLimit = 400 }

    func cached(_ item: FileItem) -> NSImage? { cache.object(forKey: key(item)) }

    /// A fresh Space budget for `folder`; thumbnails already made stay cached.
    func resetBudget(for folder: URL) { madeInFolder[folder.path(percentEncoded: false)] = nil }

    func load(_ item: FileItem, size: CGSize) async -> NSImage? {
        if let hit = cached(item) { return hit }
        let onSpace = CloudFiles.isStreaming(item.url)  // Space or a cloud placeholder
        let folder = item.url.deletingLastPathComponent().path(percentEncoded: false)
        guard ThumbnailPolicy.allows(onSpace: onSpace, size: item.size, madeInFolder: madeInFolder[folder] ?? 0) else { return nil }
        if onSpace {
            // Scrolling past a card cancels its task: wait, so only cards that stay visible download.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return nil }
            madeInFolder[folder, default: 0] += 1
        }
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url, size: size, scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        guard let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage else { return nil }
        cache.setObject(image, forKey: key(item))
        return image
    }

    private func key(_ item: FileItem) -> NSString {
        "\(item.url.path(percentEncoded: false))|\(item.modified.timeIntervalSinceReferenceDate)" as NSString
    }
}
