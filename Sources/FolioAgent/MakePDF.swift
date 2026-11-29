public import FolioCode
import FolioConvert
import FolioKit
import Foundation

/// `folio_make_pdf` and `folio pdf`: Markdown straight to a typeset PDF, no file round trip.
extension Agent {
    public struct MakePDFOptions: Sendable {
        /// Markdown text. Exactly one of `markdown` and `path`.
        public var markdown: String?
        public var path: String?
        /// A `.pdf` file path, or a folder. Default: next to `path`.
        public var output: String?
        public var design = DesignedPDF.Options()

        public init() {}
    }

    /// Generous for any real document; it bounds the work one call can ask for.
    static let maxMarkdownBytes = 4_000_000

    public static func makePDF(_ request: MakePDFOptions, context: ToolContext) async -> ToolOutput {
        let start = ContinuousClock.now
        do {
            let markdown: String
            let source: URL?
            switch (request.markdown, request.path) {
            case (let text?, nil):
                markdown = text
                source = nil
            case (nil, let path?):
                let url = try context.policy.check(path, .read)
                guard Engine.fileSize(url) <= maxMarkdownBytes else { throw ConvertError(.tooLarge, "That Markdown file is over 4 MB.") }
                guard let data = FileManager.default.contents(atPath: url.path) else {
                    throw ConvertError(.notFound, "Folio couldn't read “\(url.lastPathComponent)”.")
                }
                markdown = String(decoding: data, as: UTF8.self)
                source = url
            default:
                throw ConvertError(.unsupportedInput, "Give either markdown or path, not both and not neither.")
            }
            guard markdown.utf8.count <= maxMarkdownBytes else { throw ConvertError(.tooLarge, "The Markdown is over 4 MB.") }

            var design = request.design
            let cwd = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
            design.baseURL = source?.deletingLastPathComponent() ?? cwd
            let policy = context.policy
            design.allowImage = { (try? policy.check($0.path, .read)) != nil }
            let target = try outputURL(request.output, source: source, policy: policy)

            let rendered = try DesignedPDF.render(markdown: markdown, options: design)
            let folder = target.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Never overwrite: a taken name gets “ 2”, as every Folio output does.
            let final = FolioTool.unique(in: folder, name: target.deletingPathExtension().lastPathComponent, ext: "pdf")
            try rendered.data.write(to: final, options: .withoutOverwriting)

            let ms = milliseconds(since: start)
            var structured: [String: JSONValue] = [
                "output": .string(final.path), "pages": .int(Int64(rendered.pages)), "bytes": .int(Int64(rendered.data.count)),
                "duration_ms": .int(Int64(ms)), "theme": .string((design.theme ?? .report).rawValue),
                "warnings": .array(rendered.warnings.map { .string($0) }),
            ]
            if let title = rendered.title { structured["title"] = .string(title) }
            let pages = rendered.pages == 1 ? "1 page" : "\(rendered.pages) pages"
            var text = "\(final.lastPathComponent)  \(pages)  \(Human.bytes(Int64(rendered.data.count)))  \(ms) ms ✓"
            for warning in rendered.warnings { text += "\nWarning: \(warning)" }
            return ToolOutput(structured: .object(structured), text: text, image: nil, isError: false, ok: 1, failed: 0)
        } catch {
            return .failure(Engine.wrap(error))
        }
    }

    /// `output` ending in .pdf is the file; anything else is a folder. Checked for write access.
    private static func outputURL(_ output: String?, source: URL?, policy: PathPolicy) throws -> URL {
        let stem = source?.deletingPathExtension().lastPathComponent ?? "Document"
        guard let output, !output.isEmpty else {
            guard let source else {
                throw ConvertError(.unsupportedInput, "Say where to save the PDF: output is required with inline markdown.")
            }
            return try policy.check(source.deletingLastPathComponent().path, .write).appending(path: "\(stem).pdf")
        }
        if output.lowercased().hasSuffix(".pdf") {
            let url = URL(filePath: output)
            let folder = try policy.check(url.deletingLastPathComponent().path.isEmpty ? "." : url.deletingLastPathComponent().path, .write)
            return folder.appending(path: url.lastPathComponent)
        }
        return try policy.check(output, .write).appending(path: "\(stem).pdf")
    }
}

extension MCPTools {
    static let makePDF = MCPTool(
        name: "folio_make_pdf",
        definition: definition(
            "folio_make_pdf", title: "Make a PDF",
            description:
                "Typeset Markdown into a finished, professionally designed PDF in well under a second: real type scale, hyphenation, booktabs-style tables (numbers right-aligned), syntax-highlighted code, figures from local image paths with alt text as captions, headings kept with their text, page numbers and PDF metadata. Pass the Markdown inline (preferred, no file needed) or a path to a .md file. The first # heading becomes the title block unless title is given. Front matter (--- title/subtitle/author/date/theme/cover ---) works too; for memo and invoice, extra front-matter keys (to, from, number, due…) become a details grid. Themes: report (serif body, default), memo (compact sans), letter (classic serif, no title block), resume (dense, sectioned), invoice (sans, numeric tables). Write content, not styling: no HTML, no colors. Never overwrites: a taken name gets “ 2”. Check the result with folio_preview.",
            input: [
                "type": "object",
                "properties": [
                    "markdown": ["type": "string", "description": "GitHub-flavored Markdown. Give this or path."],
                    "path": ["type": "string", "description": "A .md file to typeset instead of inline markdown."],
                    "output": [
                        "type": "string",
                        "description": "Where to save: a .pdf path or a folder. Required with inline markdown; default next to path.",
                    ],
                    "theme": [
                        "type": "string", "enum": .array(DesignedPDF.Theme.allCases.map { .string($0.rawValue) }), "default": "report",
                    ],
                    "paper": ["type": "string", "enum": ["letter", "a4"], "default": "letter"],
                    "title": ["type": "string"], "subtitle": ["type": "string"], "author": ["type": "string"],
                    "date": ["type": "string", "description": "Printed as given, e.g. “12 March 2026”."],
                    "cover": ["type": "boolean", "default": false, "description": "A separate cover page with the title block."],
                ],
            ],
            output: [
                "type": "object",
                "properties": [
                    "output": ["type": "string"], "pages": ["type": "integer"], "bytes": ["type": "integer"],
                    "duration_ms": ["type": "integer"], "theme": ["type": "string"], "title": ["type": "string"],
                    "warnings": ["type": "array", "items": ["type": "string"]], "error": errorSchema,
                ],
            ],
            readOnly: false, idempotent: false)
    ) { args, context in
        var request = Agent.MakePDFOptions()
        request.markdown = try args.string("markdown")
        request.path = try args.string("path")
        request.output = try args.string("output")
        request.design.theme = try args.choice("theme", DesignedPDF.Theme.allCases)
        request.design.paper = try args.choice("paper", DesignedPDF.Paper.allCases)
        request.design.title = try args.string("title")
        request.design.subtitle = try args.string("subtitle")
        request.design.author = try args.string("author")
        request.design.date = try args.string("date")
        request.design.cover = try args.bool("cover")
        return await Agent.makePDF(request, context: context)
    }
}

extension CLI {
    static let pdfCommand = Command(
        name: "pdf", summary: "Typeset Markdown into a designed PDF",
        help: """
            Usage: folio pdf <file.md | -> [--out FILE.pdf|DIR] [options]

            Typesets Markdown (a file, or stdin with -) into a PDF in well under a second.
            Never overwrites: a taken name gets “ 2”.

              --out PATH        a .pdf file or a folder (required when reading stdin)
              --theme NAME      report | memo | letter | resume | invoice (default report)
              --paper SIZE      letter | a4 (default letter)
              --title TEXT      default: the first # heading or front-matter title
              --subtitle TEXT
              --author TEXT
              --date TEXT
              --cover           put the title block on its own cover page
              --json            print the result as JSON
            """,
        values: ["out", "theme", "paper", "title", "subtitle", "author", "date"],
        flags: ["cover", "json"]
    ) { inv in
        var request = Agent.MakePDFOptions()
        let input = try inv.single()
        if input == "-" {
            request.markdown = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        } else {
            request.path = input
        }
        request.output = inv.value("out")
        request.design.theme = try inv.choice("theme", DesignedPDF.Theme.allCases)
        request.design.paper = try inv.choice("paper", DesignedPDF.Paper.allCases)
        request.design.title = inv.value("title")
        request.design.subtitle = inv.value("subtitle")
        request.design.author = inv.value("author")
        request.design.date = inv.value("date")
        if inv.has("cover") { request.design.cover = true }
        let output = await Agent.makePDF(request, context: ToolContext(policy: .standard()))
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
