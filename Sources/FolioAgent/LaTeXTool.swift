import CoreGraphics
import FolioConvert
import FolioKit
import FolioLaTeX
import Foundation

/// `folio_latex` and `folio latex`: compile a LaTeX document and get its problems back as
/// data, with lines, plain-English messages and suggested fixes. Or check it without compiling.
extension Agent {
    public struct LaTeXOptions: Sendable {
        public enum Action: String, Sendable, CaseIterable { case compile, check, engines }
        public var action = Action.compile
        public var path: String?
        /// A folder or a `.pdf` path to copy the PDF to. Default: the PDF stays in Folio's build cache.
        public var output: String?
        /// Tectonic only: let it fetch missing packages from its bundle server.
        public var allowDownloads = false
        /// Include layout notes (overfull and underfull boxes).
        public var includeLayout = false
        public init() {}
    }

    public static func latex(_ request: LaTeXOptions, context: ToolContext) async -> ToolOutput {
        let start = ContinuousClock.now
        do {
            switch request.action {
            case .engines:
                let engines = TeXEngine.detect()
                let list: [JSONValue] = engines.map {
                    ["kind": .string($0.kind.rawValue), "name": .string($0.name), "path": .string($0.executable.path)]
                }
                let text =
                    engines.isEmpty
                    ? "No TeX engine found. Install MacTeX, or set up Tectonic in Folio’s LaTeX editor."
                    : engines.map { "\($0.name)  \($0.executable.path)" }.joined(separator: "\n")
                return ToolOutput(structured: ["engines": .array(list)], text: text, image: nil, isError: false, ok: 1, failed: 0)
            case .check:
                let url = try source(request.path, policy: context.policy)
                return try check(url, policy: context.policy, start: start)
            case .compile:
                let url = try source(request.path, policy: context.policy)
                return try await compile(url, request: request, context: context, start: start)
            }
        } catch {
            return .failure(Engine.wrap(error))
        }
    }

    private static func source(_ path: String?, policy: PathPolicy) throws -> URL {
        guard let path, !path.isEmpty else { throw ConvertError(.unsupportedInput, "“path” is required: a .tex file.") }
        let url = try policy.check(path, .read)
        guard FileManager.default.fileExists(atPath: url.path) else { throw ConvertError(.notFound, "There’s no file at \(path).") }
        guard ["tex", "ltx", "latex"].contains(url.pathExtension.lowercased()) else {
            throw ConvertError(.unsupportedInput, "“\(url.lastPathComponent)” isn’t a .tex file.")
        }
        guard Engine.fileSize(url) <= 8_000_000 else { throw ConvertError(.tooLarge, "That .tex file is over 8 MB.") }
        return url
    }

    private static func compile(
        _ url: URL, request: LaTeXOptions, context: ToolContext, start: ContinuousClock.Instant
    ) async throws -> ToolOutput {
        guard let engine = TeXEngine.detect().first else {
            throw ConvertError(
                .unavailable, "No TeX engine is installed.",
                hint: "Install MacTeX (tug.org/mactex) or BasicTeX, or open the file in Folio and set up Tectonic.")
        }
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let project = TeXProject.load(for: url, text: text)
        // Every file the compile reads must be inside the allowed folders.
        try checkReads(project, policy: context.policy)
        var compile = TeXCompiler.Request(root: project.root, engine: engine)
        compile.allowDownloads = request.allowDownloads
        var known = TeXLog.Known()
        known.labels = project.labels.map(\.key) + TeXStructure.parse(text).labels.map(\.key)
        known.citations = project.bibliography.map(\.key)
        known.commands = project.commands
        compile.known = known
        context.progress?(0.1, project.root.lastPathComponent)
        let result = try await TeXCompiler.compile(compile)

        var pdfPath = result.pdf
        if let pdf = result.pdf, let output = request.output, !output.isEmpty {
            pdfPath = try copy(pdf, to: output, stem: project.root.deletingPathExtension().lastPathComponent, policy: context.policy)
        }
        let shown = result.diagnostics.filter { request.includeLayout || $0.severity != .badbox }
        let folder = project.folder
        func item(_ d: TeXDiagnostic) -> JSONValue {
            var o: [String: JSONValue] = ["message": .string(d.message), "tex": .string(d.raw), "severity": .string(d.severity.rawValue)]
            if let file = d.file { o["file"] = .string(resolve(file, in: folder)) }
            if let line = d.line { o["line"] = .int(Int64(line)) }
            if let fix = d.fix { o["fix"] = .string(fix.title) }
            return .object(o)
        }
        let errors = shown.filter { $0.severity == .error }
        let warnings = shown.filter { $0.severity != .error }
        let ms = milliseconds(since: start)
        var structured: [String: JSONValue] = [
            "ok": .bool(result.succeeded), "engine": .string(engine.kind.rawValue), "root": .string(project.root.path),
            "duration_ms": .int(Int64(ms)), "errors": .array(errors.map(item)), "warnings": .array(warnings.map(item)),
            "needs_downloads": .bool(result.needsDownloads),
            "log": .string(compile.outputDirectory.appending(path: project.root.deletingPathExtension().lastPathComponent + ".log").path),
        ]
        if let pdfPath {
            structured["pdf"] = .string(pdfPath.path)
            if let pages = CGPDFDocument(pdfPath as CFURL)?.numberOfPages { structured["pages"] = .int(Int64(pages)) }
        }
        var summary = result.pdf != nil ? "\(pdfPath?.lastPathComponent ?? "PDF")  \(ms) ms" : "No PDF  \(ms) ms"
        summary += errors.isEmpty ? (result.pdf != nil ? " ✓" : "") : "  \(errors.count) error\(errors.count == 1 ? "" : "s")"
        for d in shown.prefix(30) {
            let location = [d.file.map { ($0 as NSString).lastPathComponent }, d.line.map(String.init)].compactMap { $0 }.joined(
                separator: ":")
            summary +=
                "\n\(d.severity.rawValue): \(location.isEmpty ? "" : location + ": ")\(d.message)\(d.fix.map { " [fix: \($0.title)]" } ?? "")"
        }
        if result.needsDownloads {
            summary += "\nTectonic needs to download packages: call again with allow_downloads true (ask the user first)."
        }
        return ToolOutput(
            structured: .object(structured), text: summary, image: nil, isError: false, ok: result.succeeded ? 1 : 0,
            failed: result.succeeded ? 0 : 1)
    }

    /// Problems you can find without compiling: undefined references and citations,
    /// unmatched environments, missing included files. Plus the outline and word count.
    private static func check(_ url: URL, policy: PathPolicy, start: ContinuousClock.Instant) throws -> ToolOutput {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let structure = TeXStructure.parse(text)
        let project = TeXProject.load(for: url, text: text)
        try checkReads(project, policy: policy)
        let labels = Set(structure.labels.map(\.key) + project.labels.map(\.key))
        let keys = Set(project.bibliography.map(\.key))
        var problems: [JSONValue] = []
        func problem(_ line: Int, _ message: String) {
            problems.append(["line": .int(Int64(line + 1)), "message": .string(message), "severity": "warning"])
        }
        for ref in structure.references {
            for key in ref.keys where !labels.contains(key) {
                problem(ref.line, "\\\(ref.command){\(key)} points to a label that doesn’t exist")
            }
        }
        if !keys.isEmpty {
            for cite in structure.citations {
                for key in cite.keys where !keys.contains(key) { problem(cite.line, "“\(key)” isn’t in the bibliography") }
            }
        }
        for open in structure.unmatched {
            problem(
                open.line,
                open.isBegin ? "\\begin{\(open.name)} has no \\end{\(open.name)}" : "\\end{\(open.name)} has no \\begin{\(open.name)}")
        }
        for include in structure.includes where include.command == "input" || include.command == "include" {
            var target = project.folder.appending(path: include.path)
            if target.pathExtension.isEmpty { target.appendPathExtension("tex") }
            if !FileManager.default.fileExists(atPath: target.path) {
                problem(include.line, "\\\(include.command){\(include.path)}: the file doesn’t exist")
            }
        }
        let outline: [JSONValue] = structure.sections.map {
            ["level": .int(Int64($0.level)), "title": .string($0.title), "line": .int(Int64($0.line + 1)), "command": .string($0.command)]
        }
        let words = TeXText.wordCount(text)
        let structured: [String: JSONValue] = [
            "root": .string(project.root.path), "outline": .array(outline), "labels": .array(labels.sorted().map { .string($0) }),
            "citations": .int(Int64(keys.count)), "problems": .array(problems), "words": .int(Int64(words)),
            "files": .array(project.sources.map { .string($0.path) }), "duration_ms": .int(Int64(milliseconds(since: start))),
        ]
        var summary =
            "\(url.lastPathComponent): \(words) words, \(structure.sections.count) sections, \(problems.count) problem\(problems.count == 1 ? "" : "s")"
        for p in problems.prefix(30) { summary += "\nwarning: \(p["line"]?.int ?? 0): \(p["message"]?.string ?? "")" }
        return ToolOutput(structured: .object(structured), text: summary, image: nil, isError: false, ok: 1, failed: 0)
    }

    /// The root, every included file, every bibliography and every image must be readable under
    /// the policy: a document can't use `\input{/etc/…}` or `../../` to reach outside.
    private static func checkReads(_ project: TeXProject, policy: PathPolicy) throws {
        _ = try policy.check(project.root.path, .read)
        for source in project.sources {
            _ = try policy.check(source.path, .read)
            let s = TeXStructure.parse((try? String(contentsOf: source, encoding: .utf8)) ?? "")
            for path in s.includes.map(\.path) + s.bibliographies {
                let url = path.hasPrefix("/") || path.hasPrefix("~") ? URL(filePath: path) : project.folder.appending(path: path)
                _ = try policy.check(url.standardizedFileURL.path, .read)
            }
        }
    }

    private static func resolve(_ file: String, in folder: URL) -> String {
        var url = file.hasPrefix("/") ? URL(filePath: file) : folder.appending(path: file)
        if url.pathExtension.isEmpty { url.appendPathExtension("tex") }
        return url.standardizedFileURL.path
    }

    /// Copies the PDF out of the build cache. Never overwrites: a taken name gets “ 2”.
    private static func copy(_ pdf: URL, to output: String, stem: String, policy: PathPolicy) throws -> URL {
        let folder: URL
        var name = stem
        if output.lowercased().hasSuffix(".pdf") {
            let url = URL(filePath: output)
            folder = try policy.check(url.deletingLastPathComponent().path.isEmpty ? "." : url.deletingLastPathComponent().path, .write)
            name = url.deletingPathExtension().lastPathComponent
        } else {
            folder = try policy.check(output, .write)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = FolioTool.unique(in: folder, name: name, ext: "pdf")
        try FileManager.default.copyItem(at: pdf, to: target)
        return target
    }
}

extension MCPTools {
    static let latex = MCPTool(
        name: "folio_latex",
        definition: definition(
            "folio_latex", title: "Compile LaTeX",
            description:
                "Use instead of running pdflatex/latexmk and reading the log. Compiles a .tex file (or the project it belongs to: a `% !TEX root` comment or the file that \\input's it) with the TeX on this Mac (latexmk from MacTeX/BasicTeX, or Tectonic) and returns errors and warnings as data: file, line, a plain-English message, TeX's own words, and a suggested fix when there is one (add a package, a likely typo, a missing \\end). Reruns for references and runs BibTeX/biber as needed. action \"check\" finds undefined references and citations, unmatched environments and missing \\input files without compiling, and returns the outline and a word count (ignoring commands and math). action \"engines\" lists installed engines. The PDF stays in Folio's build cache unless output is given; never overwrites. Tectonic only downloads packages when allow_downloads is true: ask the user first.",
            input: [
                "type": "object",
                "properties": [
                    "path": ["type": "string", "description": "The .tex file."],
                    "action": ["type": "string", "enum": ["compile", "check", "engines"], "default": "compile"],
                    "output": ["type": "string", "description": "A folder or .pdf path to copy the PDF to."],
                    "allow_downloads": [
                        "type": "boolean", "default": false,
                        "description": "Tectonic only: let it fetch missing LaTeX packages from its bundle server.",
                    ],
                    "include_layout": ["type": "boolean", "default": false, "description": "Also return overfull/underfull box notes."],
                ],
            ],
            output: [
                "type": "object",
                "properties": [
                    "ok": ["type": "boolean"], "pdf": ["type": "string"], "pages": ["type": "integer"], "engine": ["type": "string"],
                    "root": ["type": "string"], "duration_ms": ["type": "integer"], "log": ["type": "string"],
                    "errors": ["type": "array", "items": ["type": "object"]], "warnings": ["type": "array", "items": ["type": "object"]],
                    "needs_downloads": ["type": "boolean"], "problems": ["type": "array", "items": ["type": "object"]],
                    "outline": ["type": "array", "items": ["type": "object"]], "words": ["type": "integer"],
                    "engines": ["type": "array", "items": ["type": "object"]], "error": errorSchema,
                ],
            ],
            readOnly: false, idempotent: true)
    ) { args, context in
        var request = Agent.LaTeXOptions()
        request.action = try args.choice("action", Agent.LaTeXOptions.Action.allCases) ?? .compile
        request.path = try args.string("path")
        request.output = try args.string("output")
        request.allowDownloads = try args.bool("allow_downloads") ?? false
        request.includeLayout = try args.bool("include_layout") ?? false
        return await Agent.latex(request, context: context)
    }
}

extension CLI {
    static let latexCommand = Command(
        name: "latex", summary: "Compile or check a LaTeX document",
        help: """
            Usage: folio latex <file.tex> [--check] [--out PATH] [--allow-downloads] [--layout] [--json]

            Compiles with the TeX on this Mac (latexmk or Tectonic) and prints errors and
            warnings with their lines, in plain English, with suggested fixes.

              --check            find problems without compiling; prints the word count
              --engines          list the TeX engines Folio can use
              --out PATH         copy the PDF to a folder or .pdf path (never overwrites)
              --allow-downloads  let Tectonic fetch packages the document needs
              --layout           include overfull/underfull box notes
              --json             print the result as JSON
            """,
        values: ["out"],
        flags: ["check", "engines", "allow-downloads", "layout", "json"]
    ) { inv in
        var request = Agent.LaTeXOptions()
        if inv.has("engines") {
            request.action = .engines
        } else {
            request.path = try inv.single()
            request.action = inv.has("check") ? .check : .compile
        }
        request.output = inv.value("out")
        request.allowDownloads = inv.has("allow-downloads")
        request.includeLayout = inv.has("layout")
        let output = await Agent.latex(request, context: ToolContext(policy: .standard()))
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
