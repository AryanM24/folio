import FolioConvert
import FolioKit
import Foundation

/// `folio_space` and `folio space`: work with Space (spacefs.com) drives through its `space` CLI.
/// Space is a cloud drive that mounts as a folder. There's no API for agents, so this runs the
/// CLI with an argument array (never a shell string), maps its errors, and parses its output
/// in pure functions. Everything about the CLI's output format is a `shortcut:` assumption.
nonisolated enum SpaceCLI {
    struct Drive: Equatable, Sendable {
        var id: String
        var name: String
        var mountPath: String?
    }

    struct Version: Equatable, Sendable {
        var at: String
        var detail: String
    }

    struct RunResult: Sendable {
        var status: Int32
        var stdout: String
        var stderr: String
        var timedOut = false
    }

    typealias Runner = @Sendable (_ exe: URL, _ args: [String], _ timeout: TimeInterval, _ stdoutTo: URL?) async -> RunResult

    struct Env: Sendable {
        var executable: URL?
        var home: URL
        var run: Runner

        static var live: Env {
            Env(executable: locate(), home: FileManager.default.homeDirectoryForCurrentUser, run: liveRun)
        }
    }

    // MARK: Finding the CLI

    static func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fixed: [String]? = nil
    ) -> URL? {
        let fixed =
            fixed ?? [
                "/Applications/Space.app/Contents/MacOS", "/usr/local/bin", "/opt/homebrew/bin",
                home.appending(path: ".local/bin").path(percentEncoded: false),
            ]
        let onPath = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for dir in onPath + fixed where !dir.isEmpty {
            let url = URL(fileURLWithPath: dir).appending(path: "space")
            var isDir: ObjCBool = false
            if FileManager.default.isExecutableFile(atPath: url.path),
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue
            {
                return url
            }
        }
        return nil
    }

    // MARK: Parsing (shortcut: formats below are assumed from docs.spacefs.com, not observed)

    /// shortcut: `space drives --json` is assumed to be an array (or `{"drives": [...]}`) of objects with an
    /// id, a name and optionally a mount path under one of the key spellings below. Fix when seen on a real install.
    static func parseDrives(_ data: Data) -> [Drive] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var items = root as? [[String: Any]] ?? []
        if let dict = root as? [String: Any], let list = (dict["drives"] ?? dict["buckets"]) as? [[String: Any]] { items = list }
        func first(_ item: [String: Any], _ keys: [String]) -> String? {
            keys.lazy.compactMap { item[$0] as? String }.first { !$0.isEmpty }
        }
        return items.compactMap { item in
            guard let id = first(item, ["id", "driveId", "bucketId", "bucket"]) else { return nil }
            return Drive(
                id: id, name: first(item, ["name", "driveName", "title"]) ?? id,
                mountPath: first(item, ["mountpoint", "mountPoint", "mountPath", "mount_path", "path"]))
        }
    }

    /// shortcut: `space mounts` is assumed to print one mount per line with an absolute path, optionally
    /// after a name and "->", e.g. "Photos -> /Users/me/Space/Photos (read-only)". Lines without a path are skipped.
    static func parseMounts(_ text: String) -> [(name: String, path: String)] {
        text.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = String(raw)
            guard let range = line.range(of: #"(^|\s)(/|~/)"#, options: .regularExpression) else { return nil }
            let start = line[range].firstIndex { $0 == "/" || $0 == "~" } ?? range.lowerBound
            var path = String(line[start...]).trimmingCharacters(in: .whitespaces)
            path = path.replacingOccurrences(of: #"\s+\([^)]*\)$"#, with: "", options: .regularExpression)
            var name = String(line[..<start]).trimmingCharacters(in: CharacterSet(charactersIn: " \t-:>→"))
            if name.isEmpty { name = URL(fileURLWithPath: path).lastPathComponent }
            return (name, path)
        }
    }

    /// shortcut: signed in unless the output says otherwise; the user is the first line minus a "Logged in as" prefix.
    static func parseWhoami(_ text: String) -> (signedIn: Bool, user: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || looksSignedOut(trimmed) { return (false, nil) }
        let line = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
        let user = line.replacingOccurrences(
            of: #"^(?i)(logged in as|signed in as|user|email)\s*:?\s*"#, with: "", options: .regularExpression)
        return (true, user)
    }

    static func looksSignedOut(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["not logged in", "not signed in", "not authenticated", "space login", "please log in", "please sign in"].contains {
            t.contains($0)
        }
    }

    /// shortcut: history is assumed to be either JSON (objects with a time/timestamp key) or one version per
    /// line starting or containing an ISO 8601 time, with the rest of the line (size, id) kept as detail.
    static func parseHistory(_ text: String) -> [Version] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("["), let items = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [[String: Any]] {
            let keys = ["time", "timestamp", "at", "modified", "date", "createdAt", "lastModified"]
            return items.compactMap { item in
                guard let at = keys.lazy.compactMap({ item[$0] as? String }).first else { return nil }
                let rest = item.filter { !keys.contains($0.key) }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
                return Version(at: at, detail: rest.joined(separator: " "))
            }
        }
        let pattern = #"\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?"#
        return trimmed.split(whereSeparator: \.isNewline).compactMap { raw in
            let line = String(raw)
            guard let range = line.range(of: pattern, options: .regularExpression) else { return nil }
            let rest = (String(line[..<range.lowerBound]) + " " + String(line[range.upperBound...]))
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t|,-"))
            return Version(at: String(line[range]).replacingOccurrences(of: " ", with: "T"), detail: rest)
        }
    }

    /// An ISO 8601 or `yyyy-MM-dd HH:mm:ss` timestamp: only digits and `-:T.Z+` and spaces, never a leading "-",
    /// so a loose string can't reach the CLI as an option.
    static func validateTime(_ text: String?) throws -> String {
        let value = (text ?? "").trimmingCharacters(in: .whitespaces)
        let bad = ConvertError(
            .unsupportedInput, "“at” must be an ISO 8601 time like 2026-03-14T09:30:00Z, or 2026-03-14 09:30:00.",
            hint: "Call folio_space with action history to see the available times.")
        guard !value.hasPrefix("-"), value.range(of: #"^[0-9\-:TZ.+ ]+$"#, options: .regularExpression) != nil else { throw bad }
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            let f = ISO8601DateFormatter()
            f.formatOptions = options
            if f.date(from: value) != nil { return value }
        }
        let plain = DateFormatter()
        plain.locale = Locale(identifier: "en_US_POSIX")
        plain.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if plain.date(from: value) != nil { return value }
        throw bad
    }

    /// Drive ids, drive paths and names go to the CLI one argument each; one that starts with "-" could be read as an option.
    static func noDash(_ value: String, _ what: String) throws -> String {
        guard !value.isEmpty, !value.hasPrefix("-") else {
            throw ConvertError(.unsupportedInput, "The \(what) “\(value)” can't start with “-”, so Folio won't pass it to Space.")
        }
        return value
    }

    // MARK: Path to drive

    /// The drive a local path lives on and its path inside the drive ("/Reports/q3.xlsx").
    /// Mount roots come from `drives --json`, `mounts` and the default `~/Space/<name>`; the longest root wins.
    static func driveLocation(
        of path: String, drives: [Drive], mounts: [(name: String, path: String)], home: URL
    ) -> (drive: Drive, path: String)? {
        let homePath = PathPolicy.resolve(home.path(percentEncoded: false))
        func expand(_ p: String) -> String { PathPolicy.resolve(p.hasPrefix("~/") ? homePath + p.dropFirst() : p) }
        var roots: [(Drive, String)] = []
        for drive in drives {
            if let m = drive.mountPath { roots.append((drive, expand(m))) }
            roots.append((drive, expand(homePath + "/Space/" + drive.name)))
            for m in mounts where m.name.caseInsensitiveCompare(drive.name) == .orderedSame { roots.append((drive, expand(m.path))) }
        }
        let parts = PathPolicy.resolve(path).split(separator: "/").map(String.init)
        var best: (Drive, Int)?
        for (drive, root) in roots {
            let r = root.split(separator: "/").map { $0.lowercased() }
            guard parts.count > r.count, Array(parts.prefix(r.count).map { $0.lowercased() }) == r else { continue }
            if best == nil || r.count > best!.1 { best = (drive, r.count) }
        }
        guard let (drive, depth) = best else { return nil }
        return (drive, "/" + parts.dropFirst(depth).joined(separator: "/"))
    }

    // MARK: Argument arrays

    static func mountArgs(drive: String, mountpoint: String?, readOnly: Bool) -> [String] {
        ["mount", drive] + (mountpoint.map { [$0] } ?? []) + (readOnly ? ["--read-only"] : [])
    }

    static func unmountArgs(_ target: String) -> [String] { ["unmount", target] }

    static func historyArgs(driveID: String, path: String) -> [String] { ["history", "--bucket", driveID, path] }

    static func showArgs(driveID: String, path: String, at: String) -> [String] { ["show", "--bucket", driveID, path, "--at", at] }

    static func restoreArgs(driveID: String, path: String, at: String) -> [String] { ["restore", "--bucket", driveID, path, "--at", at] }

    static func uploadArgs(sources: [String], driveID: String, folder: String, detach: Bool) -> [String] {
        ["upload"] + sources + ["\(driveID):\(folder)"] + (detach ? ["--detach"] : [])
    }

    /// A drive-relative folder with a leading slash and no `..`.
    static func normalizeFolder(_ folder: String?) throws -> String {
        let parts = (folder ?? "/").split(separator: "/").map(String.init).filter { $0 != "." }
        guard !parts.contains("..") else { throw ConvertError(.unsupportedInput, "“folder” can't contain “..”.") }
        return "/" + parts.joined(separator: "/")
    }

    /// Drive names and ids go to the CLI as one argument each; one that looks like an option is refused.
    static func plainName(_ value: String?, _ key: String) throws -> String {
        guard let value, !value.isEmpty, !value.hasPrefix("-") else {
            throw ConvertError(.unsupportedInput, "“\(key)” is required and can't start with “-”.")
        }
        return value
    }

    // MARK: Running

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.lock(); value = true; lock.unlock() }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// stdout goes to a file (`stdoutTo` or a temp one) so a big `show` never sits in memory.
    @Sendable static func liveRun(exe: URL, args: [String], timeout: TimeInterval, stdoutTo: URL?) async -> RunResult {
        await withCheckedContinuation { continuation in
            let fm = FileManager.default
            let outURL = stdoutTo ?? fm.temporaryDirectory.appending(path: "folio-space-\(UUID().uuidString).out")
            let errURL = fm.temporaryDirectory.appending(path: "folio-space-\(UUID().uuidString).err")
            if stdoutTo == nil { fm.createFile(atPath: outURL.path, contents: nil) }
            fm.createFile(atPath: errURL.path, contents: nil)
            nonisolated(unsafe) let process = Process()
            let timedOut = Flag()
            do {
                process.executableURL = exe
                process.arguments = args
                process.environment = ProcessInfo.processInfo.environment.merging(["NO_COLOR": "1"]) { $1 }
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = try FileHandle(forWritingTo: outURL)
                process.standardError = try FileHandle(forWritingTo: errURL)
                process.terminationHandler = { p in
                    func text(_ url: URL) -> String {
                        String(decoding: ((try? Data(contentsOf: url)) ?? Data()).prefix(4_000_000), as: UTF8.self)
                    }
                    let out = stdoutTo == nil ? text(outURL) : ""
                    let err = text(errURL)
                    if stdoutTo == nil { try? FileManager.default.removeItem(at: outURL) }
                    try? FileManager.default.removeItem(at: errURL)
                    continuation.resume(
                        returning: RunResult(status: p.terminationStatus, stdout: out, stderr: err, timedOut: timedOut.isSet))
                }
                try process.run()
            } catch {
                if stdoutTo == nil { try? fm.removeItem(at: outURL) }
                try? fm.removeItem(at: errURL)
                continuation.resume(returning: RunResult(status: 127, stdout: "", stderr: "\(error.localizedDescription)"))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning {
                    timedOut.set()
                    process.terminate()
                    // A CLI that ignores SIGTERM would otherwise hang the call; kill it after a grace period.
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    }
                }
            }
        }
    }

    static let notInstalled = ConvertError(
        .unavailable, "Space isn't installed.",
        hint:
            "Install Space from spacefs.com and sign in with space login in Terminal. Folio looks for the space command on PATH and in /Applications/Space.app, /usr/local/bin, /opt/homebrew/bin and ~/.local/bin."
    )

    /// Runs the CLI and maps failures to plain messages.
    static func call(_ env: Env, _ args: [String], timeout: TimeInterval = 60, stdoutTo: URL? = nil) async throws -> RunResult {
        guard let exe = env.executable else { throw notInstalled }
        let result = await env.run(exe, args, timeout, stdoutTo)
        if result.timedOut {
            throw ConvertError(
                .internal, "space \(args.first ?? "") timed out after \(Int(timeout)) s.",
                hint: "Check the connection, or run it in Terminal to see what it's waiting for.")
        }
        guard result.status == 0 else {
            let message = (result.stderr.isEmpty ? result.stdout : result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            if looksSignedOut(message) {
                throw ConvertError(
                    .unavailable, "Not signed in to Space: run space login in Terminal.", hint: "Folio never handles Space credentials.")
            }
            throw ConvertError(.internal, "space \(args.first ?? "") failed (exit \(result.status)): \(String(message.prefix(400)))")
        }
        return result
    }
}

extension Agent {
    public struct SpaceOptions: Sendable {
        public enum Action: String, Sendable, CaseIterable { case status, drives, mount, unmount, history, show, restore, upload }
        public var action = Action.status
        /// A drive name (mount, unmount, upload).
        public var drive: String?
        /// A local path on a Space drive (history, show, restore).
        public var path: String?
        /// Local files to upload.
        public var paths: [String] = []
        /// ISO 8601 time of the version (show, restore).
        public var at: String?
        public var outputDir: String?
        public var mountpoint: String?
        public var readOnly = false
        /// Drive folder to upload into, such as /Reports.
        public var folder: String?
        public var detach = false
        /// Restore only: report what would happen and change nothing.
        public var dryRun = true
        public init() {}
    }

    static func space(_ o: SpaceOptions, context: ToolContext, env: SpaceCLI.Env = .live) async -> ToolOutput {
        do {
            switch o.action {
            case .status: return await spaceStatus(env)
            case .drives:
                let drives = try await spaceDrives(env)
                let list = drives.map(spaceJSON)
                let text =
                    drives.isEmpty
                    ? "No Space drives." : drives.map { "\($0.name)  \($0.id)  \($0.mountPath ?? "")" }.joined(separator: "\n")
                return spaceOK(["drives": .array(list)], text)
            case .mount:
                let drive = try SpaceCLI.plainName(o.drive, "drive")
                let mountpoint = try o.mountpoint.map { try context.policy.check($0, .write).path(percentEncoded: false) }
                let r = try await SpaceCLI.call(env, SpaceCLI.mountArgs(drive: drive, mountpoint: mountpoint, readOnly: o.readOnly))
                return spaceOK(
                    ["mounted": .string(drive), "output": .string(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines))],
                    "Mounted \(drive).")
            case .unmount:
                var target = try SpaceCLI.plainName(o.drive ?? o.path, "drive")
                if target.hasPrefix("/") || target.hasPrefix("~") {
                    target = try context.policy.check(target, .read).path(percentEncoded: false)
                }
                _ = try await SpaceCLI.call(env, SpaceCLI.unmountArgs(target))
                return spaceOK(["unmounted": .string(target)], "Unmounted \(target).")
            case .history:
                let (url, drive, rel) = try await spaceLocate(o.path, .read, context, env)
                let r = try await SpaceCLI.call(env, SpaceCLI.historyArgs(driveID: drive.id, path: rel))
                let versions = SpaceCLI.parseHistory(r.stdout)
                let json: [JSONValue] = versions.map { ["at": .string($0.at), "detail": .string($0.detail)] }
                return spaceOK(
                    ["path": .string(url.path), "drive": spaceJSON(drive), "drive_path": .string(rel), "versions": .array(json)],
                    versions.isEmpty ? "No versions found." : versions.map { "\($0.at)  \($0.detail)" }.joined(separator: "\n"))
            case .show:
                let at = try SpaceCLI.validateTime(o.at)
                let (url, drive, rel) = try await spaceLocate(o.path, .read, context, env)
                let folder = try context.policy.check(o.outputDir ?? url.deletingLastPathComponent().path, .write)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let stem = url.deletingPathExtension().lastPathComponent
                let stamp = at.replacingOccurrences(of: ":", with: "-")
                let target = FolioTool.unique(in: folder, name: "\(stem) (version \(stamp))", ext: url.pathExtension)
                guard FileManager.default.createFile(atPath: target.path, contents: nil) else {
                    throw ConvertError(.internal, "Couldn't create \(target.lastPathComponent).")
                }
                do {
                    _ = try await SpaceCLI.call(
                        env, SpaceCLI.showArgs(driveID: drive.id, path: rel, at: at), timeout: 600, stdoutTo: target)
                } catch {
                    try? FileManager.default.removeItem(at: target)
                    throw error
                }
                let bytes = Engine.fileSize(target)
                return spaceOK(
                    ["output": .string(target.path), "bytes": .int(Int64(bytes)), "at": .string(at), "source": .string(url.path)],
                    "Wrote the \(at) version to \(target.path) (\(bytes) bytes).")
            case .restore:
                let at = try SpaceCLI.validateTime(o.at)
                let (url, drive, rel) = try await spaceLocate(o.path, .write, context, env)
                let args = SpaceCLI.restoreArgs(driveID: drive.id, path: rel, at: at)
                if o.dryRun {
                    let note =
                        "Dry run: nothing changed. Restoring rewrites the live file with the \(at) version; the current content stays in the version history. Confirm with the user, then call again with dry_run false."
                    return spaceOK(
                        [
                            "dry_run": true, "would_run": .array((["space"] + args).map { .string($0) }), "path": .string(url.path),
                            "drive": spaceJSON(drive), "drive_path": .string(rel), "at": .string(at),
                        ], note)
                }
                _ = try await SpaceCLI.call(env, args)
                return spaceOK(
                    ["dry_run": false, "restored": true, "path": .string(url.path), "at": .string(at)],
                    "Restored \(url.lastPathComponent) to its \(at) version. The previous content is still in the version history.")
            case .upload:
                let name = try SpaceCLI.plainName(o.drive, "drive")
                guard !o.paths.isEmpty else { throw ConvertError(.unsupportedInput, "“paths” needs at least one local file.") }
                let sources = try o.paths.map { path -> String in
                    let url = try context.policy.check(path, .read)
                    var isFolder: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else {
                        throw ConvertError(.notFound, "There's no file at \(path).")
                    }
                    // The CLI would upload a folder's whole tree, including files the folder rules deny
                    // (a home folder holds ~/.ssh), so agents upload files only.
                    guard !isFolder.boolValue else {
                        throw ConvertError(
                            .unsupportedInput, "\(url.lastPathComponent) is a folder. Upload files, for example from folio_find's results.")
                    }
                    return url.path
                }
                let folder = try SpaceCLI.normalizeFolder(o.folder)
                let drives = try await spaceDrives(env)
                guard let drive = drives.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.id == name }) else {
                    throw ConvertError(
                        .notFound, "There's no Space drive called “\(name)”.", hint: "Call folio_space with action drives to list them.")
                }
                _ = try SpaceCLI.noDash(drive.id, "drive id")
                let r = try await SpaceCLI.call(
                    env, SpaceCLI.uploadArgs(sources: sources, driveID: drive.id, folder: folder, detach: o.detach),
                    timeout: o.detach ? 60 : 900)
                return spaceOK(
                    [
                        "uploaded": .int(Int64(sources.count)), "drive": spaceJSON(drive), "folder": .string(folder),
                        "detached": .bool(o.detach),
                        "output": .string(String(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))),
                    ],
                    "Uploaded \(sources.count) item\(sources.count == 1 ? "" : "s") to \(drive.name):\(folder)\(o.detach ? " (running in the background; see space uploads)" : "")."
                )
            }
        } catch {
            return .failure(Engine.wrap(error))
        }
    }

    private static func spaceOK(_ structured: [String: JSONValue], _ text: String) -> ToolOutput {
        ToolOutput(structured: .object(structured), text: text, image: nil, isError: false, ok: 1, failed: 0)
    }

    private static func spaceJSON(_ d: SpaceCLI.Drive) -> JSONValue {
        ["id": .string(d.id), "name": .string(d.name), "mount_path": d.mountPath.map { .string($0) } ?? .null]
    }

    private static func spaceDrives(_ env: SpaceCLI.Env) async throws -> [SpaceCLI.Drive] {
        SpaceCLI.parseDrives(Data(try await SpaceCLI.call(env, ["drives", "--json"]).stdout.utf8))
    }

    /// The checked local URL, its drive and its path in the drive; a path off every drive is an error.
    private static func spaceLocate(
        _ path: String?, _ access: PathPolicy.Access, _ context: ToolContext, _ env: SpaceCLI.Env
    ) async throws -> (URL, SpaceCLI.Drive, String) {
        guard let path, !path.isEmpty else { throw ConvertError(.unsupportedInput, "“path” is required: a file on a Space drive.") }
        let url = try context.policy.check(path, access)
        let drives = try await spaceDrives(env)
        let mounts = SpaceCLI.parseMounts((try? await SpaceCLI.call(env, ["mounts"]).stdout) ?? "")
        guard let found = SpaceCLI.driveLocation(of: url.path, drives: drives, mounts: mounts, home: env.home) else {
            throw ConvertError(
                .unsupportedInput, "That file isn't on a Space drive.",
                hint: "Space drives mount under ~/Space by default. Call folio_space with action status to see where they are mounted.")
        }
        _ = try SpaceCLI.noDash(found.drive.id, "drive id")
        _ = try SpaceCLI.noDash(found.path, "drive path")
        return (url, found.drive, found.path)
    }

    private static func spaceStatus(_ env: SpaceCLI.Env) async -> ToolOutput {
        guard let exe = env.executable else {
            return spaceOK(
                ["installed": false, "signed_in": false, "drives": [], "mounts": [], "hint": .string(SpaceCLI.notInstalled.hint ?? "")],
                SpaceCLI.notInstalled.message + " " + (SpaceCLI.notInstalled.hint ?? ""))
        }
        let who = await env.run(exe, ["whoami"], 30, nil)
        let (signedIn, user) = who.status == 0 ? SpaceCLI.parseWhoami(who.stdout) : (false, nil)
        var drives: [SpaceCLI.Drive] = []
        var mounts: [(name: String, path: String)] = []
        if signedIn {
            let d = await env.run(exe, ["drives", "--json"], 30, nil)
            if d.status == 0 { drives = SpaceCLI.parseDrives(Data(d.stdout.utf8)) }
            let m = await env.run(exe, ["mounts"], 30, nil)
            if m.status == 0 { mounts = SpaceCLI.parseMounts(m.stdout) }
        }
        let mountJSON: [JSONValue] = mounts.map { ["name": .string($0.name), "path": .string($0.path)] }
        var text =
            signedIn
            ? "Space is installed. Signed in as \(user ?? "unknown")."
            : "Space is installed but not signed in: run space login in Terminal."
        if !mounts.isEmpty { text += "\nMounted: " + mounts.map { "\($0.name) at \($0.path)" }.joined(separator: ", ") }
        return spaceOK(
            [
                "installed": true, "path": .string(exe.path), "signed_in": .bool(signedIn), "user": user.map { .string($0) } ?? .null,
                "drives": .array(drives.map(spaceJSON)), "mounts": .array(mountJSON),
            ], text)
    }
}

extension MCPTools {
    static let space = MCPTool(
        name: "folio_space",
        definition: definition(
            "folio_space", title: "Space drives",
            description:
                "Use instead of shelling out to the space CLI or guessing Space mount paths. Works with Space (spacefs.com) cloud drives, which mount as folders (default ~/Space/<Drive>). Actions: status (is Space installed, who is signed in, which drives are mounted and where); drives (list them); mount and unmount (by drive name); history (the saved versions of a file, from its local path); show (writes a past version to a NEW file next to the original, or in output_dir, and returns its path; the content never comes back in the response); restore (puts a past version back as the live file: it REWRITES the file, so confirm with the user first; dry_run defaults to true and only reports what would happen, and the old content stays in the version history); upload (local files to a drive folder). Space streams files on demand, so reading a whole file downloads it. If Space isn't installed or signed in the tool says so; Folio never handles Space credentials, so ask the user to run space login in Terminal.",
            input: [
                "type": "object",
                "properties": [
                    "action": [
                        "type": "string", "enum": .array(Agent.SpaceOptions.Action.allCases.map { .string($0.rawValue) }),
                        "default": "status",
                    ],
                    "drive": ["type": "string", "description": "Drive name (mount, unmount, upload)."],
                    "path": ["type": "string", "description": "Local path of a file on a Space drive (history, show, restore)."],
                    "paths": ["type": "array", "items": ["type": "string"], "description": "Local files or folders to upload."],
                    "at": ["type": "string", "description": "ISO 8601 time of the version, as listed by history (show, restore)."],
                    "output_dir": ["type": "string", "description": "show: folder for the new file. Default: next to the original."],
                    "mountpoint": ["type": "string", "description": "mount: where to mount. Default ~/Space/<Drive>."],
                    "read_only": ["type": "boolean", "default": false, "description": "mount: read-only."],
                    "folder": ["type": "string", "default": "/", "description": "upload: drive folder, such as /Reports."],
                    "detach": [
                        "type": "boolean", "default": false,
                        "description": "upload: return at once and let Space finish in the background.",
                    ],
                    "dry_run": [
                        "type": "boolean", "default": true,
                        "description": "restore: only report what would happen. Set false after the user confirms.",
                    ],
                ],
            ],
            output: [
                "type": "object",
                "properties": [
                    "installed": ["type": "boolean"], "signed_in": ["type": "boolean"], "user": ["type": "string"],
                    "drives": ["type": "array", "items": ["type": "object"]], "mounts": ["type": "array", "items": ["type": "object"]],
                    "versions": ["type": "array", "items": ["type": "object"]], "output": ["type": "string"],
                    "dry_run": ["type": "boolean"], "would_run": ["type": "array", "items": ["type": "string"]],
                    "error": errorSchema,
                ],
            ],
            readOnly: false, idempotent: false)
    ) { args, context in
        var o = Agent.SpaceOptions()
        o.action = try args.choice("action", Agent.SpaceOptions.Action.allCases) ?? .status
        o.drive = try args.string("drive")
        o.path = try args.string("path")
        if o.action == .upload { o.paths = try args.paths() }
        o.at = try args.string("at")
        o.outputDir = try args.string("output_dir")
        o.mountpoint = try args.string("mountpoint")
        o.readOnly = try args.bool("read_only") ?? false
        o.folder = try args.string("folder")
        o.detach = try args.bool("detach") ?? false
        o.dryRun = try args.bool("dry_run") ?? true
        return await Agent.space(o, context: context)
    }
}

extension CLI {
    static let spaceCommand = Command(
        name: "space", summary: "Work with Space (spacefs.com) drives",
        help: """
            Usage: folio space <action> [args] [--json]

              folio space status
              folio space drives
              folio space mount <drive> [--mountpoint DIR] [--read-only]
              folio space unmount <drive|path>
              folio space history <file>
              folio space show <file> --at TIME [--out DIR]     write a past version to a new file
              folio space restore <file> --at TIME [--apply]    dry run unless --apply; rewrites the file
              folio space upload <files…> --drive NAME [--folder /Reports] [--detach]

            Runs the space command for you and maps its errors. TIME is ISO 8601, as history prints it.
            Sign in with space login in Terminal first; Folio never handles Space credentials.
            """,
        values: ["at", "out", "drive", "folder", "mountpoint"],
        flags: ["read-only", "apply", "detach", "json"]
    ) { inv in
        guard let name = inv.positionals.first, let action = Agent.SpaceOptions.Action(rawValue: name) else {
            throw UsageError("Say what to do: \(Agent.SpaceOptions.Action.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        var o = Agent.SpaceOptions()
        o.action = action
        let rest = Array(inv.positionals.dropFirst())
        switch action {
        case .mount, .unmount:
            o.drive = rest.first ?? inv.value("drive")
            o.mountpoint = inv.value("mountpoint") ?? (rest.count > 1 ? rest[1] : nil)
        case .upload:
            o.paths = rest
            o.drive = inv.value("drive")
        default: o.path = rest.first
        }
        o.at = inv.value("at")
        o.outputDir = inv.value("out")
        o.readOnly = inv.has("read-only")
        o.folder = inv.value("folder")
        o.detach = inv.has("detach")
        o.dryRun = !inv.has("apply")
        let output = await Agent.space(o, context: ToolContext(policy: .standard()))
        if inv.has("json") {
            print(output.structured.encoded)
        } else if output.isError {
            printError(output.text)
        } else {
            print(output.text)
        }
        return exitCode(ok: output.ok, failed: output.failed)
    }
}
