public import Foundation

/// A LaTeX project as Folio sees it: the root file to compile, the files around it, and the
/// labels, commands and bibliography entries from every file it includes.
public nonisolated struct TeXProject: Sendable {
    public struct File: Sendable, Hashable, Identifiable {
        /// Relative to the project folder, with `/`.
        public var path: String
        public var url: URL
        public var isFolder: Bool
        public var children: [File]?
        public var id: String { path }
    }

    public var folder: URL
    public var root: URL
    public var tree: [File] = []
    /// Every file path, project-relative, for `\input` and `\includegraphics` completion.
    public var paths: [String] = []
    public var labels: [TeXStructure.Label] = []
    public var commands: [String] = []
    public var bibliography: [BibTeX.Entry] = []
    /// The project's .tex files (root first), as `\input`/`\include` reach them.
    public var sources: [URL] = []

    static let shown: Set<String> = [
        "tex", "bib", "sty", "cls", "bst", "png", "jpg", "jpeg", "pdf", "eps", "svg", "txt", "md", "csv", "dat", "tikz",
    ]
    static let skipped: Set<String> = [".git", "node_modules", "build", "out", ".folio", "_minted"]

    /// Loads the project around `file`. `text` is the editor's current text for `file`, which
    /// may be newer than the disk copy.
    public static func load(for file: URL, text: String) -> TeXProject {
        let structure = TeXStructure.parse(text)
        let root = findRoot(for: file, structure: structure)
        var project = TeXProject(folder: root.deletingLastPathComponent(), root: root)
        let base = project.folder
        project.tree = listing(base, relative: "", depth: 0, budget: 600)
        project.paths = flatten(project.tree).filter { !$0.isFolder }.map(\.path)

        // Walk \input/\include from the root, at most 200 files.
        var queue = [root]
        var seen = Set<URL>()
        var bibNames: [String] = []
        while let next = queue.first, seen.count < 200 {
            queue.removeFirst()
            let key = next.standardizedFileURL
            guard seen.insert(key).inserted else { continue }
            let body = key == file.standardizedFileURL ? text : ((try? String(contentsOf: next, encoding: .utf8)) ?? "")
            let s = key == file.standardizedFileURL ? structure : TeXStructure.parse(body)
            project.sources.append(next)
            if key != file.standardizedFileURL { project.labels += s.labels }
            project.commands += s.commands
            bibNames += s.bibliographies
            for include in s.includes where include.command == "input" || include.command == "include" || include.command == "subfile" {
                var url = base.appending(path: include.path)
                if url.pathExtension.isEmpty { url.appendPathExtension("tex") }
                if FileManager.default.fileExists(atPath: url.path) { queue.append(url) }
            }
        }
        // Bibliography: the named .bib files, or every .bib in the folder when none is named.
        var bibURLs = bibNames.map { name -> URL in
            let url = base.appending(path: name)
            return url.pathExtension == "bib" ? url : url.appendingPathExtension("bib")
        }
        if bibURLs.isEmpty { bibURLs = project.paths.filter { $0.hasSuffix(".bib") }.map { base.appending(path: $0) } }
        for url in bibURLs {
            if let bib = try? String(contentsOf: url, encoding: .utf8) { project.bibliography += BibTeX.parse(bib) }
        }
        return project
    }

    /// `% !TEX root`, else this file if it has `\documentclass`, else a `.tex` file nearby that includes it.
    static func findRoot(for file: URL, structure: TeXStructure) -> URL {
        let folder = file.deletingLastPathComponent()
        if let magic = structure.magicRoot {
            let url = URL(filePath: magic, relativeTo: folder).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        if structure.hasDocument { return file }
        let name = file.deletingPathExtension().lastPathComponent
        for candidateFolder in [folder, folder.deletingLastPathComponent()] {
            let files = (try? FileManager.default.contentsOfDirectory(at: candidateFolder, includingPropertiesForKeys: nil)) ?? []
            for candidate in files where candidate.pathExtension == "tex" && candidate != file {
                guard let text = try? String(contentsOf: candidate, encoding: .utf8), text.contains("\\documentclass") else { continue }
                let s = TeXStructure.parse(text)
                if s.includes.contains(where: { URL(filePath: $0.path).deletingPathExtension().lastPathComponent == name }) {
                    return candidate
                }
            }
        }
        return file
    }

    static func listing(_ folder: URL, relative: String, depth: Int, budget: Int) -> [File] {
        guard depth < 5, budget > 0 else { return [] }
        let items =
            (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])) ?? []
        var out: [File] = []
        var remaining = budget
        for url in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            guard remaining > 0 else { break }
            let name = url.lastPathComponent
            let path = relative.isEmpty ? name : relative + "/" + name
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            if isFolder {
                guard !skipped.contains(name) else { continue }
                let children = listing(url, relative: path, depth: depth + 1, budget: remaining)
                if !children.isEmpty {
                    out.append(File(path: path, url: url, isFolder: true, children: children))
                    remaining -= flatten(children).count + 1
                }
            } else if shown.contains(url.pathExtension.lowercased()) {
                out.append(File(path: path, url: url, isFolder: false, children: nil))
                remaining -= 1
            }
        }
        // Folders first, like Finder's "Keep folders on top".
        return out.filter(\.isFolder) + out.filter { !$0.isFolder }
    }

    static func flatten(_ files: [File]) -> [File] { files.flatMap { [$0] + flatten($0.children ?? []) } }
}
