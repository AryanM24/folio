import CryptoKit
public import Foundation

/// A TeX engine on this Mac. Folio never bundles one (TeX Live is GPL); it uses what's
/// installed, or a Tectonic binary the person chose to download (see ``TectonicInstaller``).
public nonisolated struct TeXEngine: Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        /// MacTeX / BasicTeX: `latexmk` drives pdfLaTeX, XeLaTeX or LuaLaTeX and BibTeX/biber.
        case latexmk
        /// One binary that fetches packages on demand and reruns BibTeX itself.
        case tectonic
    }
    public var kind: Kind
    public var executable: URL

    public var name: String { kind == .latexmk ? "latexmk (TeX Live)" : "Tectonic" }

    /// Where TeX distributions and package managers put their binaries. A GUI app's PATH
    /// doesn't include them, so these are searched explicitly.
    static let searchFolders = ["/Library/TeX/texbin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]

    /// Every engine found, preferred first: latexmk, then Tectonic (Folio's own copy first).
    public static func detect(environment: [String: String] = ProcessInfo.processInfo.environment) -> [TeXEngine] {
        var folders = searchFolders
        for folder in (environment["PATH"] ?? "").split(separator: ":").map(String.init) where !folders.contains(folder) {
            folders.append(folder)
        }
        let fm = FileManager.default
        func find(_ name: String) -> URL? {
            folders.lazy.map { URL(filePath: $0).appending(path: name) }.first { fm.isExecutableFile(atPath: $0.path) }
        }
        var out: [TeXEngine] = []
        if let latexmk = find("latexmk") { out.append(TeXEngine(kind: .latexmk, executable: latexmk)) }
        if fm.isExecutableFile(atPath: TectonicInstaller.binary.path) {
            out.append(TeXEngine(kind: .tectonic, executable: TectonicInstaller.binary))
        }
        if let tectonic = find("tectonic"), tectonic != TectonicInstaller.binary {
            out.append(TeXEngine(kind: .tectonic, executable: tectonic))
        }
        return out
    }
}

public nonisolated struct TeXCompileResult: Sendable {
    public var engine: TeXEngine
    /// `nil` when TeX produced no pages.
    public var pdf: URL?
    public var synctex: URL?
    public var log: String
    public var diagnostics: [TeXDiagnostic]
    public var duration: Duration
    /// Tectonic ran offline and is missing packages: ask before allowing downloads.
    public var needsDownloads: Bool
    public var errors: Int { diagnostics.filter { $0.severity == .error }.count }
    public var warnings: Int { diagnostics.filter { $0.severity == .warning }.count }
    public var succeeded: Bool { pdf != nil && errors == 0 }
}

public nonisolated enum TeXCompiler {
    public struct Request: Sendable {
        /// The file with `\documentclass`.
        public var root: URL
        public var engine: TeXEngine
        /// Where the PDF, log and SyncTeX go. Default: a per-project folder in Caches, so the
        /// source folder stays clean.
        public var outputDirectory: URL
        /// Tectonic only: may it download missing packages from its bundle server?
        public var allowDownloads = false
        public var known = TeXLog.Known()
        public var timeout: Duration = .seconds(180)

        public init(root: URL, engine: TeXEngine, outputDirectory: URL? = nil) {
            self.root = root
            self.engine = engine
            self.outputDirectory = outputDirectory ?? TeXCompiler.buildFolder(for: root)
        }
    }

    /// `~/Library/Caches/Folio/LaTeX/<name>-<hash>`: one stable folder per project root.
    public static func buildFolder(for root: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let digest = SHA256.hash(data: Data(root.standardizedFileURL.path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let stem = root.deletingPathExtension().lastPathComponent.filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(32)
        return caches.appending(path: "Folio/LaTeX/\(stem)-\(digest)", directoryHint: .isDirectory)
    }

    public static func compile(_ request: Request) async throws -> TeXCompileResult {
        let start = ContinuousClock.now
        let out = request.outputDirectory
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let stem = request.root.deletingPathExtension().lastPathComponent
        let pdf = out.appending(path: stem + ".pdf")
        let logURL = out.appending(path: stem + ".log")
        // A stale PDF must never pass for a fresh one (and Tectonic skips rewriting an unchanged PDF).
        try? FileManager.default.removeItem(at: pdf)

        var arguments: [String]
        switch request.engine.kind {
        case .latexmk:
            // -norc: a project's latexmkrc is Perl and runs on load; a downloaded project must not
            // run code just by being compiled. No shell escape, for the same reason.
            // The engine choice goes first so the options after it apply to its command too.
            arguments = [
                engineFlag(for: request.root), "-norc", "-no-shell-escape", "-interaction=nonstopmode", "-file-line-error", "-synctex=1",
                "-outdir=\(out.path)", "-f",
            ]
        case .tectonic:
            arguments = [
                "-X", "compile", "--untrusted", "-Z", "continue-on-errors", "--synctex", "--keep-logs", "--keep-intermediates", "-o",
                out.path,
            ]
            if !request.allowDownloads { arguments.append("--only-cached") }
        }
        // "./name" so a file called "-something.tex" can't be read as an option.
        arguments.append("./" + request.root.lastPathComponent)

        let folder = request.root.deletingLastPathComponent()
        let project = TeXProject.load(for: request.root, text: (try? String(contentsOf: request.root, encoding: .utf8)) ?? "")
        let profile = sandboxProfile(
            project: folder, output: out, engine: request.engine.executable,
            projectFiles: [request.root] + project.sources + project.paths.map { folder.appending(path: $0) },
            tectonicCacheWritable: request.engine.kind == .tectonic && request.allowDownloads)
        // TeX Live's format and font caches go to a private folder in the build folder, so one
        // document can't leave files behind that another document loads.
        let texmfVar = out.appending(path: "texmf-var")
        let run = try await ProcessRunner.run(
            URL(filePath: "/usr/bin/sandbox-exec"), arguments: ["-p", profile, request.engine.executable.path] + arguments,
            in: folder, timeout: request.timeout, environment: ["TEXMFVAR": texmfVar.path, "TEXMFCONFIG": texmfVar.path])

        let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? (try? String(contentsOf: logURL, encoding: .isoLatin1)) ?? ""
        var diagnostics = TeXLog.parse(log, rootFolder: request.root.deletingLastPathComponent(), known: request.known)
        let stderr = run.stderr + "\n" + run.stdout
        if request.engine.kind == .tectonic, log.isEmpty || diagnostics.isEmpty {
            for d in TeXLog.parseTectonicOutput(stderr, known: request.known)
            where !diagnostics.contains(where: { $0.line == d.line && $0.file == d.file && $0.severity == d.severity }) {
                diagnostics.append(d)
            }
        }
        let needsDownloads =
            request.engine.kind == .tectonic && !request.allowDownloads
            && diagnostics.contains { $0.raw.contains("not found") && $0.raw.contains("File `") }
        if run.timedOut {
            diagnostics.insert(
                TeXDiagnostic(
                    severity: .error, file: nil, line: nil,
                    message: "The compile took longer than \(request.timeout.components.seconds) seconds and was stopped",
                    raw: "timeout"), at: 0)
        } else if run.status != 0, diagnostics.allSatisfy({ $0.severity != .error }), !needsDownloads {
            let detail =
                stderr.split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init)
                ?? "exit \(run.status)"
            diagnostics.insert(
                TeXDiagnostic(
                    severity: .error, file: nil, line: nil, message: "The compiler stopped: \(TeXLog.plainTectonic(detail))", raw: detail),
                at: 0)
        }
        let fresh = FileManager.default.fileExists(atPath: pdf.path)
        let synctex = [stem + ".synctex.gz", stem + ".synctex"].map { out.appending(path: $0) }.first {
            FileManager.default.fileExists(atPath: $0.path)
        }
        return TeXCompileResult(
            engine: request.engine, pdf: fresh ? pdf : nil, synctex: synctex, log: log, diagnostics: diagnostics,
            duration: ContinuousClock.now - start, needsDownloads: needsDownloads)
    }

    /// The OS sandbox every TeX run gets: in the home folder it may read only the project, its
    /// build folder and TeX's own caches and settings, and write only the build folder and those
    /// caches. Other disks are off limits too. The TeX tree and system fonts stay readable;
    /// nothing else is writable except temporary files. This holds whatever the document's macros expand to.
    static func sandboxProfile(
        project: URL, output: URL, engine: URL, projectFiles: [URL] = [], tectonicCacheWritable: Bool = false
    )
        -> String
    {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path
        func real(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        func quoted(_ path: String) -> String {
            "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let tectonicCache = home + "/Library/Caches/TectonicProject.Tectonic"
        // Read-only: TeX's own settings and packages. Nothing a document writes can land here.
        let settings =
            [
                "Library/Application Support/TectonicProject.Tectonic", "Library/texlive", "Library/texmf", ".texlive", ".texmf-var",
                ".texmf-config",
            ]
            .map { home + "/" + $0 } + [tectonicCache, home + "/Library/Fonts"]
        // A project in home itself, Desktop, Documents or Downloads mustn't open up the whole
        // folder: then only the project's own files are readable.
        let folder = real(project)
        // The file list comes partly from the document (\\input paths), so it's untrusted: keep only
        // files whose real path (symlinks resolved) is inside the real project folder.
        let inside = Set(projectFiles.map(real)).filter { $0.hasPrefix(folder + "/") && !$0.contains("/../") }.sorted()
        let broad = [home, "/"] + ["Desktop", "Documents", "Downloads", "Library"].map { home + "/" + $0 }
        let projectRule =
            broad.contains(folder) || home.hasPrefix(folder + "/")
            ? (["(literal \(quoted(folder)))"] + inside.map { "(literal \(quoted($0)))" }).joined(separator: " ")
            : "(subpath \(quoted(folder)))"
        let engineRule = ["(literal \(quoted(engine.standardizedFileURL.path)))", "(literal \(quoted(real(engine))))"].joined(
            separator: " ")
        let readable = [projectRule, engineRule, "(subpath \(quoted(real(output))))"] + settings.map { "(subpath \(quoted($0)))" }
        // Only the build folder is writable, plus Tectonic's package cache when downloads are on.
        let writable = ["(subpath \(quoted(real(output))))"] + (tectonicCacheWritable ? ["(subpath \(quoted(tectonicCache)))"] : [])
        return """
            (version 1)
            (allow default)
            (deny file-read-data (subpath \(quoted(home))) (subpath "/Volumes"))
            (allow file-read-data \(readable.joined(separator: " ")))
            (deny file-write* (subpath \(quoted(home))) (subpath "/Volumes") (subpath "/Library") (subpath "/Applications") (subpath "/usr") (subpath "/opt"))
            (allow file-write* \(writable.joined(separator: " ")))
            """
    }

    /// XeLaTeX for fontspec documents, LuaLaTeX for luacode ones, pdfLaTeX otherwise.
    static func engineFlag(for root: URL) -> String {
        let text = (try? String(contentsOf: root, encoding: .utf8)) ?? ""
        let packages = Set(TeXStructure.parse(text).packages)
        // --safer: Lua in a document can't run programs or write outside the build, even with shell escape off.
        if packages.contains("luacode") || packages.contains("luatexja") || text.contains("% !TEX program = lualatex") {
            return "-lualatex=lualatex --safer --nosocket --no-shell-escape %O %S"
        }
        if packages.contains("fontspec") || packages.contains("unicode-math") || packages.contains("polyglossia")
            || text.contains("% !TEX program = xelatex")
        {
            return "-xelatex"
        }
        return "-pdf"
    }
}

/// Runs a command, collecting its output, stopping it on cancellation or timeout.
nonisolated enum ProcessRunner {
    struct Output: Sendable {
        var status: Int32
        var stdout: String
        var stderr: String
        var timedOut: Bool
    }

    static func run(
        _ executable: URL, arguments: [String], in folder: URL, timeout: Duration, environment extra: [String: String] = [:]
    ) async throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = folder
        var environment = ProcessInfo.processInfo.environment
        // latexmk calls pdflatex, bibtex and biber by name.
        environment["PATH"] = (TeXEngine.searchFolders + [environment["PATH"] ?? ""]).joined(separator: ":")
        environment["max_print_line"] = "10000"  // unwrapped log lines
        // Paranoid file access (TeX Live): no absolute or `..` paths, so a document can only read
        // and write inside its own folder and the TeX tree.
        environment["openin_any"] = "p"
        environment["openout_any"] = "p"
        environment.merge(extra) { _, new in new }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let collector = Collector()
        outPipe.fileHandleForReading.readabilityHandler = { handle in collector.append(handle.availableData, error: false) }
        errPipe.fileHandleForReading.readabilityHandler = { handle in collector.append(handle.availableData, error: true) }

        let done = AsyncStream<Int32>.makeStream()
        process.terminationHandler = {
            done.continuation.yield($0.terminationStatus); done.continuation.finish()
        }
        try process.run()
        let timer = Task {
            try? await Task.sleep(for: timeout)
            if process.isRunning {
                collector.timedOut = true
                terminate(process)
            }
        }
        let status = await withTaskCancellationHandler {
            var status: Int32 = -1
            for await s in done.stream { status = s }
            return status
        } onCancel: {
            terminate(process)
        }
        timer.cancel()
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        collector.append(drain(outPipe.fileHandleForReading), error: false)
        collector.append(drain(errPipe.fileHandleForReading), error: true)
        try Task.checkCancellation()
        return collector.output(status: status)
    }

    /// SIGTERM, then SIGKILL two seconds later if it's still there.
    private static func terminate(_ process: Process) {
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak process] in
            if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// What's left in the pipe right now, without waiting for EOF: a child that outlived the engine (a killed
    /// latexmk's pdflatex) can keep the write end open forever.
    private static func drain(_ handle: FileHandle) -> Data {
        let fd = handle.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while data.count < 4_000_000 {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data()
        private var err = Data()
        private var _timedOut = false
        var timedOut: Bool {
            get { lock.withLock { _timedOut } }
            set { lock.withLock { _timedOut = newValue } }
        }
        func append(_ data: Data, error: Bool) {
            guard !data.isEmpty else { return }
            lock.withLock {
                // Bounded: a runaway \loop shouldn't eat memory.
                if error { if err.count < 4_000_000 { err.append(data) } } else if out.count < 4_000_000 { out.append(data) }
            }
        }
        func output(status: Int32) -> ProcessRunner.Output {
            lock.withLock {
                ProcessRunner.Output(
                    status: status, stdout: String(decoding: out, as: UTF8.self), stderr: String(decoding: err, as: UTF8.self),
                    timedOut: _timedOut)
            }
        }
    }
}
