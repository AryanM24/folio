import CArchive
import FolioKit
public import Foundation

/// The system libarchive (`/usr/lib/libarchive.2.dylib`, through `CArchive`): list, extract and create archives.
///
/// Every function blocks, so call it from a GCD thread, never the Swift concurrency pool. Each call opens its
/// own `archive *`: the C API isn’t `Sendable`.
///
/// Extraction is defensive (research §3.3): entries with absolute paths or `..` components are left out,
/// symbolic links are made only when they point inside the destination (relative, no `..`), nothing is
/// written through an existing link, the entry count and the bytes written are capped against bombs, and an
/// encrypted entry without a password stops with `ENCRYPTED` instead of half-extracting.
public nonisolated enum LibArchive {
    public struct Entry: Sendable, Hashable, Identifiable {
        public enum Kind: Sendable, Hashable { case file, directory, symlink, other }
        /// The path inside the archive, without a leading `./` or trailing `/`.
        public var path: String
        public var kind: Kind
        /// `nil` when the archive doesn’t say (a single `.gz` stream).
        public var size: Int64?
        public var modified: Date?
        public var isEncrypted: Bool
        public var id: String { path }
    }

    public struct Listing: Sendable {
        public var entries: [Entry]
        /// libarchive’s name for the container: "ZIP 2.0 (deflation)", "POSIX pax interchange format", "RAR5"…
        public var formatName: String
        public var isEncrypted: Bool { entries.contains(where: \.isEncrypted) }
        public var totalSize: Int64 { entries.reduce(0) { $0 + ($1.size ?? 0) } }
    }

    /// Caps against archive bombs.
    public struct Limits: Sendable {
        public var maxBytes: Int64
        public var maxEntries: Int
        public init(maxBytes: Int64, maxEntries: Int = 200_000) {
            self.maxBytes = maxBytes
            self.maxEntries = maxEntries
        }

        /// 200 times the archive’s size, at least 2 GB: real archives rarely expand more; bombs expand millions of times.
        public static func `default`(for archive: URL) -> Limits {
            let size = (try? archive.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return Limits(maxBytes: max(2 << 30, size.multipliedReportingOverflow(by: 200).partialValue))
        }
    }

    public struct Report: Sendable {
        /// Files, folders and links written.
        public var written = 0
        public var bytes: Int64 = 0
        /// Entries left out for safety (unsafe paths, links leaving the folder, devices).
        public var skipped: [String] = []
    }

    public enum Level: Sendable { case normal, max }

    /// `.gz`, `.bz2` and `.xz` hold one compressed stream, not a container: they’re read with the `raw` format
    /// (and without `mtree`, which misdetects plain text).
    public static func isSingleStream(_ format: Format) -> Bool { [.gz, .bz2, .xz].contains(format) }

    // MARK: List

    public static func list(_ url: URL, format: Format? = nil, password: String? = nil) throws -> Listing {
        let reader = try Reader(url, format: format, password: password, limits: Limits.default(for: url))
        var entries: [Entry] = []
        while let entry = try reader.next() { entries.append(entry) }
        return Listing(entries: entries, formatName: reader.formatName)
    }

    // MARK: Extract

    /// Extracts into `destination` (created if needed). `only` limits it to these paths and everything under them.
    @discardableResult
    public static func extract(
        _ url: URL, format: Format? = nil, to destination: URL, only: Set<String>? = nil, password: String? = nil,
        limits: Limits? = nil
    ) throws -> Report {
        let fm = FileManager.default
        let reader = try Reader(url, format: format, password: password, limits: limits ?? .default(for: url))
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        var report = Report()
        while let entry = try reader.next() {
            guard let path = safePath(entry.path) else {
                report.skipped.append(entry.path)
                continue
            }
            if let only, !only.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { continue }
            if entry.isEncrypted && password == nil { throw encrypted(url) }
            let target = destination.appending(path: path)
            let parent = target.deletingLastPathComponent()
            if let link = reader.hardlink {
                let source = safePath(link).map { destination.appending(path: $0) }
                guard let source, fm.fileExists(atPath: source.path) else {
                    report.skipped.append(entry.path)
                    continue
                }
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                try? fm.removeItem(at: target)
                try fm.copyItem(at: source, to: target)
                report.written += 1
                continue
            }
            switch entry.kind {
            case .directory:
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            case .symlink:
                guard let link = reader.symlink, isSafeLink(link) else {
                    report.skipped.append(entry.path)
                    continue
                }
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                try? fm.removeItem(at: target)
                try fm.createSymbolicLink(atPath: target.path, withDestinationPath: link)
            case .file:
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                // O_NOFOLLOW: never write through a link, even one this archive made.
                let fd = open(target.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { throw ConvertError(.internal, "Couldn’t write \(path): \(String(cString: strerror(errno))).") }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                report.bytes += try reader.readData { try handle.write(contentsOf: $0) }
                try handle.close()
                var attributes: [FileAttributeKey: Any] = [.posixPermissions: Int(reader.permissions & 0o777 | 0o600)]
                if let modified = entry.modified { attributes[.modificationDate] = modified }
                try? fm.setAttributes(attributes, ofItemAtPath: target.path)
            case .other:
                report.skipped.append(entry.path)
                continue
            }
            report.written += 1
        }
        return report
    }

    /// Extracts into a new item inside `folder` and returns it: the archive’s only top-level item under its own
    /// name, or else a folder named after the archive (Finder-style " 2" when taken). Works in a hidden folder
    /// first, so a failure leaves nothing behind.
    public static func extract(
        _ url: URL, format: Format? = nil, into folder: URL, only: Set<String>? = nil, password: String? = nil
    ) throws -> URL {
        let fm = FileManager.default
        let staging = folder.appending(path: ".folio-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        try extract(url, format: format, to: staging, only: only, password: password)
        let items = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: [.isDirectoryKey])
        if items.count == 1, let item = items.first {
            let isFolder = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            let ext = isFolder ? "" : item.pathExtension
            let name = ext.isEmpty ? item.lastPathComponent : item.deletingPathExtension().lastPathComponent
            let output = FolioTool.unique(in: folder, name: name, ext: ext)
            try fm.moveItem(at: item, to: output)
            return output
        }
        let output = FolioTool.unique(in: folder, name: Format.stem(of: url), ext: "")
        try fm.moveItem(at: staging, to: output)
        return output
    }

    /// `a/./b/` → `a/b`; `nil` for absolute paths, `..` components and empty names.
    public static func safePath(_ path: String) -> String? {
        guard !path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let parts = path.split(separator: "/").filter { $0 != "." }
        guard !parts.isEmpty, !parts.contains("..") else { return nil }
        return parts.joined(separator: "/")
    }

    /// A link target that can only reach inside the folder its link is in: relative and without `..`.
    /// (Lexical checks that allow `..` are fooled by links through other links, so `..` is refused outright.)
    static func isSafeLink(_ target: String) -> Bool {
        !target.isEmpty && !target.hasPrefix("/") && !target.contains("\0") && !target.split(separator: "/").contains("..")
    }

    static func encrypted(_ url: URL) -> ConvertError {
        ConvertError(
            .encrypted, "\(url.lastPathComponent) is password-protected.",
            hint: "Open it in the Folio app to enter the password. The CLI and MCP server never take passwords.")
    }

    // MARK: Create

    /// Writes `items` (files and folders, each at the archive’s top level) as `format`. Folders are walked without
    /// following links; links are stored as links. `.DS_Store`, `__MACOSX` and `._*` files are left out.
    /// `.gz`, `.bz2` and `.xz` take exactly one file. A folder for which `skip` returns true (a denied folder found
    /// below an allowed one) is left out with everything in it.
    public static func create(
        _ items: [URL], to output: URL, format: Format, level: Level = .normal, skip: (URL) -> Bool = { _ in false }
    ) throws {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        if isSingleStream(format) {
            guard items.count == 1, let item = items.first, (try? item.resourceValues(forKeys: keys))?.isRegularFile == true
            else { throw ConvertError(.unsupportedPair, "A \(format.title) holds one file. Pick zip, tar or 7z for several.") }
            let writer = try Writer(output, format: format, level: level)
            try writer.add(item, as: item.lastPathComponent)
            return try writer.close()
        }
        let writer = try Writer(output, format: format, level: level)
        for item in items {
            try writer.add(item, as: item.lastPathComponent)
            let values = try item.resourceValues(forKeys: keys)
            guard values.isDirectory == true, values.isSymbolicLink != true,
                let walk = FileManager.default.enumerator(at: item, includingPropertiesForKeys: Array(keys))
            else { continue }
            let base = item.standardizedFileURL.pathComponents.count
            while let url = walk.nextObject() as? URL {
                if isJunk(url.lastPathComponent) {
                    // skipDescendants() after a file would skip the last folder instead.
                    guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
                    walk.skipDescendants()
                    continue
                }
                // Every entry, not just folders: a denied file can sit inside an allowed folder.
                if skip(url) {
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { walk.skipDescendants() }
                    continue
                }
                let relative = url.standardizedFileURL.pathComponents.dropFirst(base).joined(separator: "/")
                try writer.add(url, as: item.lastPathComponent + "/" + relative)
            }
        }
        try writer.close()
    }

    static func isJunk(_ name: String) -> Bool { name == ".DS_Store" || name == "__MACOSX" || name.hasPrefix("._") }

    // MARK: - libarchive handles

    /// One `archive *` opened for reading, with the bomb budget.
    final class Reader {
        let handle: OpaquePointer
        let url: URL
        let raw: Bool
        let limits: Limits
        private var entry: OpaquePointer?
        private var count = 0
        private var bytes: Int64 = 0

        init(_ url: URL, format: Format?, password: String?, limits: Limits) throws {
            guard let handle = archive_read_new() else { throw ConvertError(.internal, "libarchive didn’t start.") }
            self.handle = handle
            self.url = url
            self.limits = limits
            raw = (format ?? Format.detect(url)).map(LibArchive.isSingleStream) ?? false
            archive_read_support_filter_all(handle)
            if raw { archive_read_support_format_raw(handle) } else { archive_read_support_format_all(handle) }
            if let password { archive_read_add_passphrase(handle, password) }
            guard archive_read_open_filename(handle, url.path, 1 << 16) == ARCHIVE_OK else { throw failure() }
        }

        deinit { archive_read_free(handle) }

        var formatName: String { archive_format_name(handle).map { String(cString: $0) } ?? "unknown" }
        var symlink: String? { archive_entry_symlink_utf8(entry).map { String(cString: $0) } }
        var hardlink: String? { archive_entry_hardlink_utf8(entry).map { String(cString: $0) } }
        var permissions: mode_t { archive_entry_perm(entry) }

        func next() throws -> Entry? {
            let status = archive_read_next_header(handle, &entry)
            if status == ARCHIVE_EOF { return nil }
            guard status >= ARCHIVE_WARN, let entry else { throw failure() }
            count += 1
            guard count <= limits.maxEntries else {
                throw ConvertError(.tooLarge, "\(url.lastPathComponent) has more than \(limits.maxEntries) entries.")
            }
            let name = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry)
            var path = name.map { String(cString: $0) } ?? ""
            // A raw stream has no name inside; use the file’s own, minus .gz/.bz2/.xz.
            if raw { path = url.deletingPathExtension().lastPathComponent }
            while path.hasPrefix("./") { path.removeFirst(2) }
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            let kind: Entry.Kind =
                switch archive_entry_filetype(entry) & UInt32(AE_IFMT) {
                case UInt32(AE_IFREG): .file
                case UInt32(AE_IFDIR): .directory
                case UInt32(AE_IFLNK): .symlink
                default: raw ? .file : .other
                }
            return Entry(
                path: path, kind: kind, size: archive_entry_size_is_set(entry) != 0 ? archive_entry_size(entry) : nil,
                modified: archive_entry_mtime_is_set(entry) != 0
                    ? Date(timeIntervalSince1970: TimeInterval(archive_entry_mtime(entry))) : nil,
                isEncrypted: archive_entry_is_encrypted(entry) != 0)
        }

        /// Streams the current entry’s bytes to `sink` and returns how many there were.
        ///
        /// Block reads, not `archive_read_data`: in the system libarchive (3.7.4) the xar reader's
        /// `archive_read_data` hands every entry after the first the previous entry's bytes again.
        /// Holes in sparse entries come out as zeros, as `archive_read_data` would give them.
        func readData(_ sink: (Data) throws -> Void) throws -> Int64 {
            var total: Int64 = 0
            while true {
                var block: UnsafeRawPointer?
                var size = 0
                var offset: Int64 = 0
                let status = archive_read_data_block(handle, &block, &size, &offset)
                if status == ARCHIVE_EOF { return total }
                guard status >= ARCHIVE_WARN, offset >= total else { throw failure() }
                while total < offset {
                    let hole = Int(min(offset - total, 1 << 16))
                    try count(hole)
                    try sink(Data(count: hole))
                    total += Int64(hole)
                }
                guard size > 0, let block else { continue }
                try count(size)
                try sink(Data(bytes: block, count: size))
                total += Int64(size)
            }
        }

        /// Adds `n` bytes to the archive's total and stops at the bomb limit.
        private func count(_ n: Int) throws {
            bytes += Int64(n)
            guard bytes <= limits.maxBytes else {
                let cap = ByteCountFormatter.string(fromByteCount: limits.maxBytes, countStyle: .file)
                throw ConvertError(
                    .tooLarge, "\(url.lastPathComponent) expands to more than \(cap).",
                    hint: "It may be an archive bomb. Folio stopped at the limit.")
            }
        }

        func failure() -> ConvertError {
            let message = archive_error_string(handle).map { String(cString: $0) } ?? "unknown error"
            let lower = message.lowercased()
            if lower.contains("passphrase") || lower.contains("encrypt") || lower.contains("password") { return encrypted(url) }
            return ConvertError(.corruptInput, "\(url.lastPathComponent) couldn’t be read: \(message).")
        }
    }

    /// One `archive *` opened for writing.
    final class Writer {
        let handle: OpaquePointer
        let output: URL
        private var closed = false

        init(_ output: URL, format: Format, level: Level) throws {
            let (container, filter): (String, String?) =
                switch format {
                case .zip: ("zip", nil)
                case .tar: ("paxr", nil)
                case .tgz: ("paxr", "gzip")
                case .tbz: ("paxr", "bzip2")
                case .txz: ("paxr", "xz")
                case .sevenZip: ("7zip", nil)
                case .iso: ("iso9660", nil)
                case .cpio: ("cpio", nil)
                case .xar: ("xar", nil)
                case .gz: ("raw", "gzip")
                case .bz2: ("raw", "bzip2")
                case .xz: ("raw", "xz")
                default: throw ConvertError(.unsupportedPair, "Folio can’t write \(format.title) files.")
                }
            guard let handle = archive_write_new() else { throw ConvertError(.internal, "libarchive didn’t start.") }
            self.handle = handle
            self.output = output
            guard archive_write_set_format_by_name(handle, container) == ARCHIVE_OK,
                filter.map({ archive_write_add_filter_by_name(handle, $0) == ARCHIVE_OK }) ?? true
            else { throw failure() }
            if level == .max, filter != nil || [.zip, .sevenZip].contains(format) {
                archive_write_set_options(handle, "compression-level=9")
            }
            guard archive_write_open_filename(handle, output.path) == ARCHIVE_OK else { throw failure() }
        }

        deinit {
            if !closed { archive_write_close(handle) }
            archive_write_free(handle)
        }

        func close() throws {
            closed = true
            guard archive_write_close(handle) == ARCHIVE_OK else { throw failure() }
        }

        func failure() -> ConvertError {
            let message = archive_error_string(handle).map { String(cString: $0) } ?? "unknown error"
            return ConvertError(.internal, "Couldn’t write \(output.lastPathComponent): \(message).")
        }

        /// Adds one file, folder or link (not following it) under `name`.
        func add(_ url: URL, as name: String) throws {
            let values = try url.resourceValues(forKeys: [
                .isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
            ])
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let entry = archive_entry_new() else { throw ConvertError(.internal, "libarchive didn’t start.") }
            defer { archive_entry_free(entry) }
            archive_entry_set_pathname_utf8(entry, name)
            archive_entry_set_perm(entry, mode_t((attributes[.posixPermissions] as? Int) ?? 0o644))
            archive_entry_set_size(entry, 0)  // cpio wants a size on folders and links too
            if let date = values.contentModificationDate { archive_entry_set_mtime(entry, time_t(date.timeIntervalSince1970), 0) }
            var source: FileHandle?
            if values.isSymbolicLink == true {
                archive_entry_set_filetype(entry, UInt32(AE_IFLNK))
                archive_entry_set_symlink_utf8(entry, try FileManager.default.destinationOfSymbolicLink(atPath: url.path))
            } else if values.isDirectory == true {
                archive_entry_set_filetype(entry, UInt32(AE_IFDIR))
            } else if values.isRegularFile == true {
                archive_entry_set_filetype(entry, UInt32(AE_IFREG))
                archive_entry_set_size(entry, Int64(values.fileSize ?? 0))
                source = try FileHandle(forReadingFrom: url)
            } else {
                return  // sockets, devices: nothing to archive
            }
            guard archive_write_header(handle, entry) >= ARCHIVE_WARN else { throw failure() }
            if let source {
                defer { try? source.close() }
                while let chunk = try source.read(upToCount: 1 << 20), !chunk.isEmpty {
                    let written = chunk.withUnsafeBytes { archive_write_data(handle, $0.baseAddress, $0.count) }
                    guard written == chunk.count else { throw failure() }
                }
            }
            guard archive_write_finish_entry(handle) >= ARCHIVE_WARN else { throw failure() }
        }
    }
}
