import CryptoKit
import FolioConvert
import Foundation

// folio_find: walk folders with typed filters and, optionally, group byte-identical files.
// What agents otherwise write os.walk + hashlib (or find | xargs shasum) for.

extension MCPTools {
    static let find = MCPTool(
        name: "folio_find",
        definition: definition(
            "folio_find", title: "Find and dedupe files",
            description:
                "Use instead of find, os.walk, glob or hashlib scripts. Lists files under local folders with filters (Folio kind such as image, pdf, video, document, spreadsheet; extensions; a name glob; size; modified dates) and returns path, size, modified date, kind and format for each, sorted as you ask. With duplicates=true it groups byte-identical files (size first, then SHA-256), so you can find copies and the space they waste (on Space drives it reads every candidate file whole, which downloads it). App bundles and other packages count as one item and are not entered. Read-only: it never moves or deletes anything.",
            input: [
                "type": "object",
                "properties": [
                    "paths": pathsSchema,
                    "recursive": ["type": "boolean", "default": true],
                    "kinds": [
                        "type": "array", "items": ["type": "string", "enum": .array(Format.Family.allCases.map { .string($0.rawValue) })],
                    ],
                    "extensions": ["type": "array", "items": ["type": "string"], "description": "e.g. [\"jpg\", \"heic\"]"],
                    "name": ["type": "string", "description": "Glob on the file name, e.g. IMG_*.JPG (case-insensitive)."],
                    "min_bytes": ["type": "integer", "minimum": 0], "max_bytes": ["type": "integer", "minimum": 0],
                    "modified_after": ["type": "string", "description": "ISO 8601 date or date-time"],
                    "modified_before": ["type": "string", "description": "ISO 8601 date or date-time"],
                    "include_hidden": ["type": "boolean", "default": false],
                    "duplicates": ["type": "boolean", "default": false, "description": "Group byte-identical files."],
                    "sort": ["type": "string", "enum": ["path", "size", "modified", "name"], "default": "path"],
                    "descending": ["type": "boolean", "default": false],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 20_000, "default": 1000],
                ],
                "required": ["paths"],
            ],
            output: [
                "type": "object",
                "properties": [
                    "files": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "path": ["type": "string"], "bytes": ["type": "integer"], "modified": ["type": "string"],
                                "kind": ["type": "string"], "format": ["type": "string"],
                            ],
                            "required": ["path", "bytes"],
                        ],
                    ],
                    "count": ["type": "integer"], "total_bytes": ["type": "integer"], "truncated": ["type": "boolean"],
                    "duplicates": ["type": "array", "items": ["type": "object"]], "wasted_bytes": ["type": "integer"],
                    "errors": ["type": "array"], "duration_ms": ["type": "integer"],
                ],
                "required": ["files", "count", "truncated", "duration_ms"],
            ],
            readOnly: true, idempotent: true)
    ) { args, context in
        var query = FindQuery()
        query.recursive = try args.bool("recursive") ?? true
        if let kinds = args.values["kinds"]?.array {
            query.kinds = try Set(
                kinds.map {
                    guard let s = $0.string, let family = Format.Family(rawValue: s) else {
                        throw ArgumentError("“kinds” must list: \(Format.Family.allCases.map(\.rawValue).joined(separator: ", ")).")
                    }
                    return family
                })
        }
        if let exts = args.values["extensions"]?.array {
            query.extensions = Set(exts.compactMap { $0.string?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
        }
        query.name = try args.string("name")
        query.minBytes = try args.int("min_bytes", in: 0...Int.max).map(Int64.init)
        query.maxBytes = try args.int("max_bytes", in: 0...Int.max).map(Int64.init)
        query.after = try args.string("modified_after").map { try FindQuery.date($0, "modified_after") }
        query.before = try args.string("modified_before").map { try FindQuery.date($0, "modified_before") }
        query.includeHidden = try args.bool("include_hidden") ?? false
        query.duplicates = try args.bool("duplicates") ?? false
        query.sort = try args.choice("sort", FindQuery.Sort.allCases) ?? .path
        query.descending = try args.bool("descending") ?? false
        query.limit = try args.int("limit", in: 1...20_000) ?? 1000
        return await Agent.findFiles(try args.paths(), query: query, context: context)
    }
}

nonisolated struct FindQuery: Sendable {
    enum Sort: String, CaseIterable, Sendable { case path, size, modified, name }
    var recursive = true
    var kinds: Set<Format.Family> = []
    var extensions: Set<String> = []
    var name: String?
    var minBytes: Int64?
    var maxBytes: Int64?
    var after: Date?
    var before: Date?
    var includeHidden = false
    var duplicates = false
    var sort = Sort.path
    var descending = false
    var limit = 1000

    static func date(_ text: String, _ key: String) throws -> Date {
        let full = ISO8601DateFormatter()
        if let d = full.date(from: text) { return d }
        let day = ISO8601DateFormatter()
        day.formatOptions = [.withFullDate]
        day.timeZone = .current
        if let d = day.date(from: text) { return d }
        throw ArgumentError("“\(key)” must be an ISO 8601 date like 2026-03-14 or 2026-03-14T09:30:00Z.")
    }

    func matches(_ url: URL, bytes: Int64, modified: Date?) -> Bool {
        let ext = url.pathExtension.lowercased()
        if !extensions.isEmpty, !extensions.contains(ext) { return false }
        if !kinds.isEmpty { guard let family = Format.detect(url)?.family, kinds.contains(family) else { return false } }
        if let minBytes, bytes < minBytes { return false }
        if let maxBytes, bytes > maxBytes { return false }
        if let after, (modified ?? .distantPast) < after { return false }
        if let before, (modified ?? .distantFuture) >= before { return false }
        if let name, fnmatch(name.lowercased(), url.lastPathComponent.lowercased(), 0) != 0 { return false }
        return true
    }
}

/// Set from the task's cancellation handler so a walk on a GCD thread can see it (`Task.isCancelled` can't be read there).
private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var set = false
    var isSet: Bool { lock.withLock { set } }
    func cancel() { lock.withLock { set = true } }
}

/// Runs a blocking walk on a GCD thread so it doesn't hold one of the few threads Swift concurrency shares between tasks.
private func offPool<T: Sendable>(_ work: @escaping @Sendable (@Sendable () -> Bool) -> T) async -> T {
    let flag = CancelFlag()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work { flag.isSet }) }
        }
    } onCancel: {
        flag.cancel()
    }
}

extension Agent {
    struct Found: Sendable {
        let url: URL
        let bytes: Int64
        let modified: Date?
    }

    struct Walk: Sendable {
        var found: [Found] = []
        var errors: [JSONValue] = []
        var scanned = 0
    }

    static let walkScanCap = 2_000_000

    /// The blocking directory walk; run it off the cooperative pool (see ``offPool(_:)``).
    static func walk(_ paths: [String], query: FindQuery, context: ToolContext, cancelled: @Sendable () -> Bool) -> Walk {
        var out = Walk()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey]
        for path in paths {
            let root: URL
            do { root = try existingFile(path, context: context) } catch {
                out.errors.append(["path": .string(path), "error": JSONValue(encoding: Engine.wrap(error))])
                continue
            }
            func consider(_ url: URL) {
                guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return }
                let isItem = v.isRegularFile == true || v.isPackage == true
                guard isItem else { return }
                let bytes = v.isPackage == true ? size(of: url) : Int64(v.fileSize ?? 0)
                if query.matches(url, bytes: bytes, modified: v.contentModificationDate) {
                    out.found.append(Found(url: url, bytes: bytes, modified: v.contentModificationDate))
                }
            }
            let rootValues = try? root.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            guard rootValues?.isDirectory == true, rootValues?.isPackage != true else {
                consider(root)
                continue
            }
            var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
            if !query.includeHidden { options.insert(.skipsHiddenFiles) }
            if !query.recursive { options.insert(.skipsSubdirectoryDescendants) }
            let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: options) { url, error in
                out.errors.append(["path": .string(url.path), "error": .string(error.localizedDescription)])
                return true
            }
            while let url = walker?.nextObject() as? URL {
                out.scanned += 1
                if out.scanned > walkScanCap || cancelled() { break }
                // Only the root was checked up front; a denied folder or file below it (~/.ssh under an
                // allowed home) must not be listed. Every entry is checked, folders also skip their contents.
                if (try? context.policy.check(url.path, .read)) == nil {
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { walker?.skipDescendants() }
                    continue
                }
                consider(url)
            }
        }
        return out
    }

    static func findFiles(_ paths: [String], query: FindQuery, context: ToolContext) async -> ToolOutput {
        let start = ContinuousClock.now
        let walked = await offPool { cancelled in walk(paths, query: query, context: context, cancelled: cancelled) }
        let found = walked.found
        let errors = walked.errors
        let scanned = walked.scanned
        let scanCap = walkScanCap

        var structured: [String: JSONValue] = [:]
        var text: [String] = []
        if query.duplicates {
            let groups = await duplicateGroups(found, context: context)
            let wasted = groups.reduce(Int64(0)) { $0 + $1.bytes * Int64($1.urls.count - 1) }
            structured["duplicates"] = .array(
                groups.prefix(query.limit).map { group in
                    [
                        "sha256": .string(group.hash), "bytes": .int(group.bytes),
                        "paths": .array(group.urls.map { .string($0.path) }),
                    ]
                })
            structured["wasted_bytes"] = .int(wasted)
            text.append(
                "\(groups.count) sets of duplicates, \(ByteCountFormatter.string(fromByteCount: wasted, countStyle: .file)) reclaimable")
        }
        let sorted = found.sorted { a, b in
            let ascending: Bool =
                switch query.sort {
                case .path: a.url.path < b.url.path
                case .name: a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
                case .size: a.bytes == b.bytes ? a.url.path < b.url.path : a.bytes < b.bytes
                case .modified: (a.modified ?? .distantPast) < (b.modified ?? .distantPast)
                }
            return query.descending ? !ascending : ascending
        }
        let iso = ISO8601DateFormatter()
        structured["files"] = .array(
            sorted.prefix(query.limit).map { file in
                var entry: [String: JSONValue] = ["path": .string(file.url.path), "bytes": .int(file.bytes)]
                if let modified = file.modified { entry["modified"] = .string(iso.string(from: modified)) }
                if let format = Format.detect(file.url) {
                    entry["format"] = .string(format.rawValue)
                    entry["kind"] = .string(format.family.rawValue)
                }
                return .object(entry)
            })
        structured["count"] = .int(Int64(found.count))
        structured["total_bytes"] = .int(found.reduce(0) { $0 + $1.bytes })
        structured["truncated"] = .bool(found.count > query.limit || scanned > scanCap)
        if !errors.isEmpty { structured["errors"] = .array(Array(errors.prefix(50))) }
        text.insert("\(found.count) files", at: 0)
        var output = done(structured, text: text.joined(separator: "; "), start: start)
        if found.isEmpty, errors.count >= paths.count { output.isError = true }
        return output
    }

    /// Byte-identical groups, largest waste first. Only files sharing a size are hashed.
    static func duplicateGroups(_ files: [Found], context: ToolContext) async -> [(hash: String, bytes: Int64, urls: [URL])] {
        let candidates = Dictionary(grouping: files.filter { $0.bytes > 0 }, by: \.bytes).values.filter { $0.count > 1 }.flatMap { $0 }
        let hashes = await withTaskGroup(of: (URL, Int64, String?).self) { group in
            var results: [(URL, Int64, String?)] = []
            var iterator = candidates.makeIterator()
            func add() -> Bool {
                guard let file = iterator.next() else { return false }
                group.addTask { (file.url, file.bytes, sha256(file.url)) }
                return true
            }
            for _ in 0..<4 where add() {}
            for await result in group {
                results.append(result)
                _ = add()
            }
            return results
        }
        var byHash: [String: (Int64, [URL])] = [:]
        for (url, bytes, hash) in hashes {
            guard let hash else { continue }
            byHash[hash, default: (bytes, [])].1.append(url)
        }
        return byHash.filter { $0.value.1.count > 1 }.map {
            (hash: $0.key, bytes: $0.value.0, urls: $0.value.1.sorted { $0.path < $1.path })
        }
        .sorted { ($0.bytes * Int64($0.urls.count - 1), $0.hash) > ($1.bytes * Int64($1.urls.count - 1), $1.hash) }
    }

    /// Streams the file in 1 MB chunks. Packages (bundles) aren't hashed.
    static func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            if Task.isCancelled { return nil }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
