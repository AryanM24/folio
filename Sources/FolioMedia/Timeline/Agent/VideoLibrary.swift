import AVFoundation
import FolioKit
public import Foundation
import UniformTypeIdentifiers

/// Reading and searching a project's media: what's in the bin, and where in the footage
/// something is on screen or was said.
public nonisolated extension VideoAgent {
    /// The bin as an agent reads it: folders, and sources with their folder, rating, tags and
    /// how many clips use them. Filter by `folder` (and what's inside it), `query` (name or tag),
    /// `kind`, `tag`, `min_rating` or `unused`; paged with `offset` and `limit`.
    static func mediaListing(_ project: URL, request: Data) throws -> Data {
        let args = try AgentArgs.parse(request)
        try args.only(["folder", "query", "kind", "tag", "min_rating", "unused", "offset", "limit", "ids"])
        let p = try load(project)
        var scope: Set<FolderID>?
        if let path = try args.string("folder") {
            guard let id = p.folder(matching: path) else { throw args.fail("No folder “\(path)”.") }
            scope = p.folderTree(id)
        }
        let query = try args.string("query")?.lowercased()
        let kind = try args.choice("kind", MediaSource.Kind.self)
        let tag = try args.string("tag")?.lowercased()
        let minRating = try args.int("min_rating") ?? 0
        let unusedOnly = try args.bool("unused") ?? false
        let wanted = try args.array("ids").map { list in
            Set(
                try list.map { value -> String in
                    guard let s = value as? String else { throw args.fail("“ids” is a list of source ids or names.") }
                    return s
                })
        }
        let used = Dictionary(grouping: p.tracks.flatMap(\.clips).compactMap(\.sourceID), by: { $0 }).mapValues(\.count)
        let matching = p.sources.filter { s in
            if let scope, !(s.folder.map(scope.contains) ?? false) { return false }
            if let query, !(s.name.lowercased().contains(query) || (s.tags ?? []).contains { $0.contains(query) }) { return false }
            if let kind, s.kind != kind { return false }
            if let tag, !(s.tags ?? []).contains(tag) { return false }
            if (s.rating ?? 0) < minRating { return false }
            if unusedOnly, used[s.id] != nil { return false }
            if let wanted, !(wanted.contains(s.id.description) || wanted.contains(s.name)) { return false }
            return true
        }
        let offset = max(0, try args.int("offset") ?? 0), limit = min(500, max(1, try args.int("limit") ?? 100))
        let page = matching.dropFirst(offset).prefix(limit)
        var out: [String: Any] = [
            "project": project.path(percentEncoded: false), "count": matching.count, "offset": offset,
            "folders": p.folders.map { ["id": $0.id.description, "path": p.folderPath($0.id)] },
            "sources": page.map { s -> [String: Any] in
                var o: [String: Any] = [
                    "id": s.id.description, "name": s.name, "path": s.path, "kind": s.kind.rawValue, "has_audio": s.hasAudio,
                    "clips_using": used[s.id] ?? 0, "missing": s.resolve() == .missing,
                ]
                if let d = s.duration { o["duration_s"] = d.json }
                if let w = s.width, let h = s.height { o["size"] = [w, h] }
                if s.folder != nil { o["folder"] = p.folderPath(s.folder) }
                if let r = s.rating { o["rating"] = r }
                if let t = s.tags { o["tags"] = t }
                return o
            },
        ]
        if offset + page.count < matching.count { out["next_offset"] = offset + page.count }
        return try encode(out)
    }

    /// Finds footage by what's on screen (Vision labels, `visual`), words in the picture (OCR,
    /// `text`), what was said (`spoken`), or likeness to a frame (`similar_to`). Searches the
    /// project's media, narrowed by `sources` or `folder`, plus any extra `paths`. Frames are
    /// sampled (`frames_per_file`, default 32) and cached; spoken search uses transcripts that
    /// exist, or makes them when `transcribe` is true. Times are in each file's own seconds.
    static func searchMedia(project: URL?, request: Data, check: @escaping PathCheck, progress: Progress? = nil) async throws -> Data {
        try await searchMedia(in: try project.map(load), request: request, check: check, progress: progress)
    }

    /// `searchMedia` on a project already in memory (the editor's, which may not be saved).
    internal static func searchMedia(
        in p: Project?, request: Data, check: @escaping PathCheck, progress: Progress? = nil
    ) async throws -> Data {
        let args = try AgentArgs.parse(request)
        try args.only([
            "query", "scopes", "sources", "folder", "paths", "similar_to", "frames_per_file", "limit", "transcribe", "language",
        ])
        let query = try args.string("query") ?? ""
        let tokens = MediaSearch.tokens(query)
        let similar = try args.object("similar_to")
        guard !tokens.isEmpty || similar != nil else { throw args.fail("Give a “query” to look for, or “similar_to”.") }
        let scopes = try Set(
            (try args.array("scopes") ?? ["visual", "text", "spoken"]).map { value -> MediaSearch.Scope in
                guard let s = value as? String, let scope = MediaSearch.Scope(rawValue: s) else {
                    throw args.fail("“scopes” takes visual, text and spoken.")
                }
                return scope
            })

        // What to search: project media (narrowed), then extra files and folders.
        struct Target { var id: SourceID?; var name: String; var url: URL; var kind: MediaSource.Kind? }
        var targets: [Target] = []
        var skipped: [[String: String]] = []
        if let p {
            var pool = p.sources
            if let path = try args.string("folder") {
                guard let id = p.folder(matching: path) else { throw args.fail("No folder “\(path)”.") }
                let tree = p.folderTree(id)
                pool = pool.filter { $0.folder.map(tree.contains) ?? false }
            }
            if let names = try args.array("sources") {
                let wanted = Set(names.compactMap { $0 as? String })
                pool = pool.filter { wanted.contains($0.id.description) || wanted.contains($0.name) }
            }
            if try args.array("paths") == nil || args.has("sources") || args.has("folder") {
                for s in pool {
                    do { targets.append(Target(id: s.id, name: s.name, url: try VideoOps.readable(s), kind: s.kind)) } catch {
                        skipped.append(["name": s.name, "error": error.localizedDescription])
                    }
                }
            }
        }
        for value in try args.array("paths") ?? [] {
            guard let path = value as? String else { throw args.fail("“paths” must be strings.") }
            for url in try VideoOps.mediaFiles(at: try check(path, false), limit: 200) {
                targets.append(Target(id: nil, name: url.lastPathComponent, url: url, kind: nil))
            }
        }
        guard !targets.isEmpty else { throw args.fail("There's no media to search.") }

        var reference: Data?
        if let similar {
            let time = try similar.double("time_s") ?? 0
            let url: URL
            if let path = try similar.string("path") {
                url = try check(path, false)
            } else if let ref = try similar.string("source"), let p, let id = try? VideoOps.sourceRef(ref, in: p), let s = p.source(id) {
                url = try VideoOps.readable(s)
            } else {
                throw args.fail("“similar_to” needs a “path”, or a “source” of the project.")
            }
            reference = MediaIndex.featurePrint(of: try await MediaIndex.image(of: url, at: time))
            guard reference != nil else { throw args.fail("Couldn't read that frame.") }
        }

        let frames = try args.int("frames_per_file") ?? 32
        let language = try args.string("language").map(Locale.init(identifier:)) ?? .current
        let transcribe = try args.bool("transcribe") ?? false
        var results: [[String: Any]] = []
        for (n, target) in targets.enumerated() {
            try Task.checkCancellation()
            progress?(Double(n) / Double(targets.count), "searching \(target.name)")
            let type = UTType(filenameExtension: target.url.pathExtension)
            let isAudio = target.kind == .audio || (target.kind == nil && type?.conforms(to: .audio) == true)
            var hits: [(MediaSearch.Hit, String)] = []
            do {
                if !isAudio, reference != nil || scopes.contains(.visual) || scopes.contains(.text) {
                    let index = try await MediaIndex.index(of: target.url, frames: frames)
                    if let reference {
                        hits += MediaSearch.similarHits(index, to: reference, distance: MediaIndex.distance).map { ($0, "similar") }
                    } else {
                        let found = MediaSearch.visualHits(index, tokens: tokens, scopes: scopes)
                        hits += found.map { ($0, $0.why.allSatisfy { $0.hasPrefix("text:") } ? "text" : "visual") }
                    }
                }
                if reference == nil, scopes.contains(.spoken), target.kind != .image, type?.conforms(to: .image) != true {
                    var transcript = target.id.flatMap { p?.transcript(for: $0) }
                    if transcript == nil { transcript = Transcriber.cached(target.url, source: target.id ?? SourceID(), locale: language) }
                    if transcript == nil, transcribe {
                        transcript = try await Transcriber.transcribe(target.url, source: target.id ?? SourceID(), locale: language) {
                            _, _ in
                        }
                    }
                    if let transcript { hits += MediaSearch.spokenHits(transcript.words, tokens: tokens).map { ($0, "spoken") } }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                skipped.append(["name": target.name, "error": error.localizedDescription])
                continue
            }
            for (hit, kind) in hits {
                var o: [String: Any] = [
                    "name": target.name, "path": target.url.path(percentEncoded: false), "kind": kind,
                    "start_s": round3(hit.start), "end_s": round3(hit.end), "score": round3(hit.score), "matched": hit.why,
                ]
                if let id = target.id { o["source"] = id.description }
                results.append(o)
            }
        }
        progress?(1, "done")
        results.sort { ($0["score"] as? Double ?? 0) > ($1["score"] as? Double ?? 0) }
        let limit = min(100, max(1, try args.int("limit") ?? 20))
        var out: [String: Any] = [
            "query": query, "searched": targets.count, "count": results.count, "results": Array(results.prefix(limit)),
        ]
        if !skipped.isEmpty { out["skipped"] = skipped }
        if scopes.contains(.spoken), !transcribe, reference == nil {
            out["note"] = "Spoken search used transcripts that already exist; set transcribe true to transcribe the rest."
        }
        return try encode(out)
    }
}
