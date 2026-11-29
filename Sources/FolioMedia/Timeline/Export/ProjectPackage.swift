import AVFoundation
import FolioKit
import Foundation
import ImageIO

/// A self-contained project: a folder holding the `.folio-video` file and a copy of every
/// source, with the project pointing at the copies by relative path. Move the folder to
/// another Mac or disk and it still opens, because relative paths win over the stored
/// absolute ones (`Project.rebased(onto:)`, applied whenever a project file is opened).
///
///     Talk.folio-package/
///         Talk.folio-video
///         Media/IMG_0420.MOV …
///         LUTs/show.cube …
nonisolated enum ProjectPackage {
    static let folderExtension = "folio-package"
    static let mediaFolder = "Media"
    static let lutFolder = "LUTs"

    struct Report: Sendable {
        var folder: URL
        var project: URL
        var copied: Int
        var bytes: Int64
        /// Sources that couldn't be found and were left pointing where they were.
        var missing: [String]
        /// Files the project names that were not copied, and why (not media, a link, denied…).
        var skipped: [(name: String, reason: String)] = []
    }

    /// Whether `url` is safe and sensible to copy into a shareable package: a regular file
    /// (not a symlink), and of the kind the project says it is. `nil` means yes; otherwise why not.
    static func rejection(_ url: URL, lut: Bool) async -> String? {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return "it can't be read" }
        if values.isSymbolicLink == true { return "it is a symbolic link" }
        guard values.isRegularFile == true else { return "it is not a regular file" }
        if lut { return (try? CubeLUT(contentsOf: url)) == nil ? "it is not a .cube LUT" : nil }
        if let image = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(image) > 0,
            CGImageSourceGetType(image) != nil
        {
            return nil
        }
        let asset = AVURLAsset(url: url)
        let tracks = (try? await asset.load(.tracks)) ?? []
        let playable = tracks.contains { $0.mediaType == .video || $0.mediaType == .audio }
        return playable ? nil : "it is not an audio, video or image file"
    }

    /// The project file inside a package folder, if `folder` is one.
    static func projectFile(in folder: URL) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.sorted().first { $0.hasSuffix("." + VideoAgent.projectExtension) }.map { folder.appending(path: $0) }
    }

    /// Copies the media into a new package at `destination` and writes the project beside it.
    /// Never replaces anything: `destination` must not exist, and a failure or cancel leaves
    /// no folder behind. `progress` reports bytes copied, 0…1.
    static func create(
        _ project: Project, at destination: URL, permit: @Sendable (URL) throws -> Void = { _ in },
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> Report {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path(percentEncoded: false)) else {
            throw FolioError("\(destination.lastPathComponent) already exists. Pick a new name; Folio never replaces a folder.")
        }
        let parent = destination.deletingLastPathComponent()
        let staging = parent.appending(path: ".\(destination.lastPathComponent).partial-\(UUID().uuidString.prefix(8))")
        do {
            try fm.createDirectory(at: staging.appending(path: mediaFolder), withIntermediateDirectories: true)
            var p = project
            var report = Report(folder: destination, project: destination, copied: 0, bytes: 0, missing: [])
            var copies: [String: String] = [:]  // original path → relative path
            var used = Set<String>()

            // Vet every file first. Only what passes is ever copied.
            var approved = Set<String>()
            func vet(_ url: URL, name: String, lut: Bool) async {
                let key = url.path(percentEncoded: false)
                if approved.contains(key) { return }
                do { try permit(url) } catch {
                    report.skipped.append((name, "not allowed: \(error.localizedDescription)"))
                    return
                }
                if let reason = await rejection(url, lut: lut) { report.skipped.append((name, reason)) } else { approved.insert(key) }
            }
            for source in p.sources {
                if let url = located(source) { await vet(url, name: source.name, lut: false) }
            }
            for reference in luts(in: p) { await vet(URL(filePath: reference.path), name: reference.name, lut: true) }

            // What there is to copy, so progress can count bytes.
            var jobs: [(from: URL, folder: String)] = []
            for source in p.sources {
                if let url = located(source), approved.contains(url.path(percentEncoded: false)) { jobs.append((url, mediaFolder)) }
            }
            for reference in luts(in: p) where approved.contains(reference.path) { jobs.append((URL(filePath: reference.path), lutFolder)) }
            let total = max(1, jobs.reduce(Int64(0)) { $0 + size(of: $1.from) })
            var done: Int64 = 0

            func copy(_ url: URL, into folder: String) throws -> String {
                let key = url.standardizedFileURL.path(percentEncoded: false)
                if let existing = copies[key] { return existing }
                try Task.checkCancellation()
                try fm.createDirectory(at: staging.appending(path: folder), withIntermediateDirectories: true)
                var name = url.lastPathComponent
                var n = 2
                while !used.insert(folder + "/" + name.lowercased()).inserted {
                    name = "\(url.deletingPathExtension().lastPathComponent) \(n).\(url.pathExtension)"
                    n += 1
                }
                let target = staging.appending(path: folder).appending(path: name)
                try fm.copyItem(at: url, to: target)
                if let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                    try? fm.setAttributes([.modificationDate: date], ofItemAtPath: target.path(percentEncoded: false))
                }
                done += size(of: target)
                report.copied += 1
                report.bytes += size(of: target)
                progress(min(1, Double(done) / Double(total)))
                copies[key] = folder + "/" + name
                return folder + "/" + name
            }

            for i in p.sources.indices {
                guard let url = located(p.sources[i]) else {
                    report.missing.append(p.sources[i].name)
                    continue
                }
                guard approved.contains(url.path(percentEncoded: false)) else { continue }
                let relative = try copy(url, into: mediaFolder)
                p.sources[i].relativePath = relative
                p.sources[i].path = destination.appending(path: relative).path(percentEncoded: false)
                p.sources[i].bookmark = nil
                p.sources[i].fingerprint = (try? Fingerprint(of: staging.appending(path: relative))) ?? p.sources[i].fingerprint
            }
            try p.mapLUTs { reference in
                guard approved.contains(reference.path) else { return }
                let relative = try copy(URL(filePath: reference.path), into: lutFolder)
                reference.relativePath = relative
                reference.path = destination.appending(path: relative).path(percentEncoded: false)
                reference.bookmark = nil
            }
            let file = destination.deletingPathExtension().lastPathComponent + "." + VideoAgent.projectExtension
            try ProjectFile.encode(p).write(to: staging.appending(path: file), options: .atomic)
            try Task.checkCancellation()
            try fm.moveItem(at: staging, to: destination)
            report.project = destination.appending(path: file)
            progress(1)
            return report
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    /// Where a source is now, wherever it moved to; `nil` when it's gone.
    private static func located(_ source: MediaSource) -> URL? {
        switch source.resolve() {
        case .found(let url), .moved(let url), .changed(let url): url
        case .missing: nil
        }
    }

    private static func size(of url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    private static func luts(in project: Project) -> [LUTReference] {
        var found: [LUTReference] = []
        var copy = project
        try? copy.mapLUTs { found.append($0) }
        return found
    }
}

nonisolated extension Project {
    /// Applies `body` to every LUT reference: clip effects and project effects.
    mutating func mapLUTs(_ body: (inout LUTReference) throws -> Void) throws {
        func map(_ effects: inout [Effect]) throws {
            for i in effects.indices {
                if case .lut(var reference) = effects[i].kind {
                    try body(&reference)
                    effects[i].kind = .lut(reference)
                }
            }
        }
        for t in tracks.indices {
            for c in tracks[t].clips.indices { try map(&tracks[t].clips[c].effects) }
        }
        if var master = settings.masterEffects {
            try map(&master)
            settings.masterEffects = master
        }
    }

    /// The project with package-relative files resolved against `folder` (where the project
    /// file is). Files that aren't there keep the path they had.
    func rebased(onto folder: URL) -> Project {
        func resolved(_ relative: String?) -> String? {
            guard let relative, !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { return nil }
            let url = folder.appending(path: relative)
            return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url.path(percentEncoded: false) : nil
        }
        var p = self
        for i in p.sources.indices {
            if let path = resolved(p.sources[i].relativePath), path != p.sources[i].path {
                p.sources[i].path = path
                p.sources[i].bookmark = nil
            }
        }
        try? p.mapLUTs { reference in
            if let path = resolved(reference.relativePath), path != reference.path {
                reference.path = path
                reference.bookmark = nil
            }
        }
        return p
    }
}
