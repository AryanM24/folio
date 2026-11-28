public import Foundation

/// Archive conversions (zip, tar.*, 7z, rar, iso…), built on the system libarchive through ``LibArchive``.
///
/// A conversion extracts into a hidden folder beside the output, with the same safety rules and bomb limits as
/// Extract, then writes the new archive from it. Converting to the same format recompresses at the highest level.
public nonisolated enum ArchiveConverter: FamilyConverter {
    public static let family: Format.Family = .archive

    /// Containers Folio writes. rar and xar are read-only here (libarchive can’t write rar).
    static let containers: [Format] = [.zip, .tar, .tgz, .tbz, .txz, .sevenZip, .iso, .cpio]
    static let streams: [Format] = [.gz, .bz2, .xz]
    /// Formats that compress, so "compress" (same format, highest level) can make them smaller.
    static let compressing: Set<Format> = [.zip, .tgz, .tbz, .txz, .sevenZip, .gz, .bz2, .xz]

    public static func targets(from source: Format) -> [Target] {
        guard source.family == .archive else { return [] }
        let candidates = LibArchive.isSingleStream(source) ? streams + containers : containers
        return candidates.filter { $0 != source || compressing.contains($0) }.map { to in
            Target(
                to: to, fidelity: .lossless, losslessAvailable: true, drops: ["owners and groups", "links that leave the archive"],
                notes: to == source ? "Recompressed at the highest level." : nil)
        }
    }

    public static func convert(_ job: Job) async throws -> Outcome {
        try await offPool { try convertNow(job) }
    }

    static func convertNow(_ job: Job) throws -> Outcome {
        let fm = FileManager.default
        let staging = job.output.deletingLastPathComponent().appending(path: ".folio-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        let report = try LibArchive.extract(job.input, format: job.source, to: staging)
        let items = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
        let level: LibArchive.Level = job.target == job.source || job.quality == .small ? .max : .normal
        try LibArchive.create(items, to: job.output, format: job.target, level: level)

        var outcome = Outcome(
            fidelity: .lossless, method: "repack",
            details: ["entries": .int(Int64(report.written)), "bytes": .int(report.bytes)],
            dropped: report.skipped.isEmpty ? [] : ["\(report.skipped.count) unsafe entries"],
            warnings: report.skipped.isEmpty ? [] : ["Left out for safety: \(report.skipped.prefix(10).joined(separator: ", "))"])
        if job.verify {
            let written = try LibArchive.list(job.output, format: job.target)
            let files = written.entries.filter { $0.kind == .file }
            let bytes = files.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
            // A single stream doesn’t record its size, so only its presence is checked.
            let passed = LibArchive.isSingleStream(job.target) ? files.count == 1 : bytes == report.bytes
            outcome.verification = Verification(
                passed: passed, checks: ["opens", "same total size"], metrics: ["files": Double(files.count), "bytes": Double(bytes)])
        }
        return outcome
    }

    public static func inspect(_ url: URL, format: Format) async throws -> [String: JSONValue] {
        let listing = try await offPool { try LibArchive.list(url, format: format) }
        let files = listing.entries.filter { $0.kind == .file }
        var meta: [String: JSONValue] = [
            "entries": .int(Int64(files.count)),
            "folders": .int(Int64(listing.entries.count { $0.kind == .directory })),
            "encrypted": .bool(listing.isEncrypted),
            "format": .string(listing.formatName),
        ]
        if !LibArchive.isSingleStream(format) { meta["total_bytes"] = .int(listing.totalSize) }
        return meta
    }

    /// The listing, one entry per line, for agents. Never the contents: use `archive.extract` for those.
    public static func extract(_ url: URL, format: Format, as kind: ExtractKind, options: ExtractOptions) async throws -> String {
        let listing = try await offPool { try LibArchive.list(url, format: format) }
        let files = listing.entries.filter { $0.kind == .file }
        let total = ByteCountFormatter.string(fromByteCount: listing.totalSize, countStyle: .file)
        var lines = [
            kind == .markdown ? "# \(url.lastPathComponent)" : url.lastPathComponent, "",
            "\(files.count) files, \(total), \(listing.formatName)\(listing.isEncrypted ? ", password-protected" : "")", "",
        ]
        for entry in listing.entries {
            let size = entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            let name = entry.path + (entry.kind == .directory ? "/" : "")
            let detail = entry.kind == .directory ? "" : size.map { " (\($0))" } ?? ""
            lines.append((kind == .markdown ? "- `\(name)`" : name) + detail)
        }
        return lines.joined(separator: "\n")
    }

    public static func resource(for job: Job) -> Resource { .io }
}
