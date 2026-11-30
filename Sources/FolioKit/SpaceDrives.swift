public import Foundation
import Synchronization

/// One mounted Space drive (spacefs.com): a cloud drive that appears as a normal folder.
public nonisolated struct SpaceDrive: Hashable, Identifiable, Sendable {
    public let name: String
    public let url: URL
    public var id: URL { url }

    public init(name: String, url: URL) {
        self.name = name
        self.url = url
    }
}

/// Finds Space drives and answers "is this file on Space?", so the app and the agent can
/// avoid reading whole files over a streaming mount.
///
/// Drives come from three places, merged: subfolders of `~/Space` that are mount points,
/// mounted volumes whose file system or name says Space, and `space mounts` when the CLI
/// is installed. Nothing here needs Space: with it absent every answer is "no drives".
public nonisolated enum SpaceDrives {
    /// Where Space mounts drives by default.
    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Space", directoryHint: .isDirectory)
    }

    private static let cache = Mutex<[SpaceDrive]>([])

    /// The drives from the last `refresh()`; cheap, so safe to read from anywhere.
    public static var current: [SpaceDrive] { cache.withLock { $0 } }

    /// Looks again (touches the disk and may run `space mounts`: call off the main thread).
    @discardableResult
    public static func refresh(useCLI: Bool = true) -> [SpaceDrive] {
        var found = mountPointsInRoot() + mountedVolumes()
        if useCLI, let cli = SpaceCLI.executable {
            let output = SpaceCLI.run(cli, ["mounts"], timeout: 3)
            if output.status == 0 {
                found += parseMounts(output.out).filter { FileManager.default.fileExists(atPath: $0.url.path(percentEncoded: false)) }
            }
        }
        var seen = Set<String>()
        let drives = found.filter { seen.insert($0.url.standardizedFileURL.path(percentEncoded: false)).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        cache.withLock { $0 = drives }
        return drives
    }

    /// True for anything under a known drive, or under `~/Space` (before the first refresh,
    /// and for drives that are mounting).
    public static func isOnSpace(_ url: URL) -> Bool { drive(containing: url) != nil }

    public static func drive(containing url: URL) -> SpaceDrive? {
        match(url, in: current, root: defaultRoot)
    }

    /// Pure: the drive among `drives` that holds `url` (the deepest wins), else a drive made
    /// from the first folder under `root`.
    public static func match(_ url: URL, in drives: [SpaceDrive], root: URL) -> SpaceDrive? {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        let best =
            drives
            .filter { contains($0.url.standardizedFileURL.path(percentEncoded: false), path) }
            .max { $0.url.path.count < $1.url.path.count }
        if let best { return best }
        let rootPath = root.standardizedFileURL.path(percentEncoded: false)
        guard path.hasPrefix(rootPath + "/") else { return nil }
        let first = path.dropFirst(rootPath.count + 1).split(separator: "/").first.map(String.init)
        return first.map { SpaceDrive(name: $0, url: root.appending(path: $0, directoryHint: .isDirectory)) }
    }

    private static func contains(_ folder: String, _ path: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// The Space app, when it's really installed (an empty `Space.app` folder doesn't count).
    public static var appURL: URL? {
        let candidates = [
            URL(fileURLWithPath: "/Applications/Space.app"), URL(fileURLWithPath: NSHomeDirectory() + "/Applications/Space.app"),
        ]
        return candidates.first {
            FileManager.default.fileExists(atPath: $0.appending(path: "Contents/Info.plist").path(percentEncoded: false))
        }
    }

    public static var isInstalled: Bool { appURL != nil || SpaceCLI.executable != nil }

    // MARK: Detection

    /// Subfolders of `~/Space` that sit on a different volume from `~/Space` itself.
    private static func mountPointsInRoot() -> [SpaceDrive] {
        let root = defaultRoot
        let keys: [URLResourceKey] = [.volumeIdentifierKey, .isDirectoryKey]
        guard let rootVolume = try? root.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier,
            let children = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
        else { return [] }
        return children.compactMap { child in
            guard let values = try? child.resourceValues(forKeys: Set(keys)), values.isDirectory == true,
                let volume = values.volumeIdentifier, !volume.isEqual(rootVolume)
            else { return nil }
            return SpaceDrive(name: child.lastPathComponent, url: child)
        }
    }

    private static func mountedVolumes() -> [SpaceDrive] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeLocalizedFormatDescriptionKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return volumes.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let name = values?.volumeName ?? url.lastPathComponent
            guard looksLikeSpace(fsType: fileSystemType(of: url), format: values?.volumeLocalizedFormatDescription, volumeName: name)
            else { return nil }
            return SpaceDrive(name: name, url: url)
        }
    }

    private static func fileSystemType(of url: URL) -> String? {
        var info = statfs()
        guard statfs(url.path(percentEncoded: false), &info) == 0 else { return nil }
        return withUnsafePointer(to: &info.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
        }
    }

    /// Pure. shortcut: the file system's real name isn't documented, so any type or format
    /// description containing "space" counts, plus a volume named exactly "Space";
    /// tighten once seen on a real mount.
    public static func looksLikeSpace(fsType: String?, format: String?, volumeName: String?) -> Bool {
        if let fsType, fsType.localizedCaseInsensitiveContains("space") { return true }
        if let format, format.localizedCaseInsensitiveContains("space") { return true }
        return volumeName?.lowercased() == "space"
    }

    // MARK: Parsing

    /// Pure: drives from `space mounts` output.
    /// shortcut: the format isn't documented. Each line is taken to hold a mount point (the
    /// first token starting with `/` or `~/`) and the drive name either before it
    /// ("Work  /Users/me/Space/Work", "Work on /…", "Work -> /…") or, failing that, the
    /// folder's name. Lines without a path (headers, blanks) are skipped.
    public static func parseMounts(_ output: String) -> [SpaceDrive] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let at = tokens.firstIndex(where: { $0.hasPrefix("/") || $0.hasPrefix("~/") }) else { return nil }
            let path = (tokens[at] as NSString).expandingTildeInPath
            let separators: Set<String> = ["on", "at", "->", "→", ":", "=>", "|"]
            let label = tokens[..<at].filter { !separators.contains($0) }.joined(separator: " ")
            let url = URL(fileURLWithPath: path, isDirectory: true)
            return SpaceDrive(name: label.isEmpty ? url.lastPathComponent : label, url: url)
        }
    }
}

/// Runs the `space` command-line tool, with arguments as an array (never a shell string)
/// and a timeout. It is only ever launched when it exists.
public nonisolated enum SpaceCLI {
    public struct Output: Sendable {
        public let status: Int32
        public let out: String
        public let err: String
        public var succeeded: Bool { status == 0 }

        public init(status: Int32, out: String, err: String) {
            self.status = status
            self.out = out
            self.err = err
        }
    }

    /// `space` on PATH, else Space's usual install locations.
    public static var executable: URL? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let home = NSHomeDirectory()
        let folders =
            path.split(separator: ":").map(String.init) + [
                "/Applications/Space.app/Contents/MacOS", "/usr/local/bin", "/opt/homebrew/bin", home + "/.local/bin",
            ]
        return folders.lazy.map { URL(fileURLWithPath: $0).appending(path: "space") }
            .first { url in
                var isDirectory: ObjCBool = false
                let path = url.path(percentEncoded: false)
                return FileManager.default.isExecutableFile(atPath: path)
                    && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
            }
    }

    private final class Buffer: @unchecked Sendable {
        let lock = NSLock()
        var out = Data()
        var err = Data()
        var timedOut = false
    }

    /// Runs `space args…` and waits (call off the main thread). With `outputFile`, stdout
    /// streams straight into that file instead of memory (for `space show`).
    public static func run(_ executable: URL, _ args: [String], outputFile: URL? = nil, timeout: TimeInterval = 20) -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        var fileHandle: FileHandle?
        if let outputFile {
            FileManager.default.createFile(atPath: outputFile.path(percentEncoded: false), contents: nil)
            fileHandle = try? FileHandle(forWritingTo: outputFile)
            process.standardOutput = fileHandle
        } else {
            process.standardOutput = outPipe
        }
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice
        defer { try? fileHandle?.close() }
        do { try process.run() } catch { return Output(status: -1, out: "", err: error.localizedDescription) }

        let buffer = Buffer()
        let group = DispatchGroup()
        for (pipe, isOut) in [(outPipe, true), (errPipe, false)] where isOut ? outputFile == nil : true {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                buffer.lock.withLock { if isOut { buffer.out = data } else { buffer.err = data } }
                group.leave()
            }
        }
        let watchdog = DispatchWorkItem {
            if process.isRunning {
                buffer.lock.withLock { buffer.timedOut = true }
                process.terminate()
                // Kill it if it ignores SIGTERM, so the read and wait below can't hang.
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        process.waitUntilExit()
        watchdog.cancel()
        group.wait()
        return buffer.lock.withLock {
            Output(
                status: buffer.timedOut ? -2 : process.terminationStatus,
                out: String(decoding: buffer.out, as: UTF8.self),
                err: buffer.timedOut ? "space timed out after \(Int(timeout)) seconds." : String(decoding: buffer.err, as: UTF8.self))
        }
    }

    /// Convenience: `run` against the installed CLI, or a failed Output when there's none.
    public static func run(_ args: [String], outputFile: URL? = nil, timeout: TimeInterval = 20) -> Output {
        guard let executable else { return Output(status: -1, out: "", err: "The space command isn't installed.") }
        return run(executable, args, outputFile: outputFile, timeout: timeout)
    }
}
