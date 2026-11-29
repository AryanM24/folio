public import Foundation

/// iCloud Drive, Dropbox, Google Drive, OneDrive and other File Provider folders keep
/// placeholders: files that are listed but whose bytes are still in the cloud, so reading
/// one (for a thumbnail or a preview) downloads it. Folio treats them like Space files.
public nonisolated enum CloudFiles {
    /// True when `url` is a placeholder whose contents aren't on this Mac yet. Reads only
    /// metadata, so it never starts a download.
    public static func isPlaceholder(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0 else { return false }
        return info.st_flags & 0x4000_0000 != 0  // SF_DATALESS
    }

    /// Reading `url` goes over the network: it's on a Space drive or is a placeholder.
    public static func isStreaming(_ url: URL) -> Bool { SpaceDrives.isOnSpace(url) || isPlaceholder(url) }
}
