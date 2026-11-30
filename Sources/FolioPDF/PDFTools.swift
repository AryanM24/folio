public import FolioKit
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// File tools owned by this module. Surfaced in the workspace's Tools view, File > Tools and
/// Finder Quick Actions. See `FolioTool`.
///
/// Each tool is a thin wrapper: load inputs, call a pure function in
/// ``PDFOperations``, write new files next to the first input. Inputs are never
/// modified.
public enum PDFTools {
    public nonisolated static let all: [FolioTool] = [
        FolioTool(
            id: "pdf.combine", title: "Combine PDFs", subtitle: "Merge files into one PDF, in the order chosen",
            symbol: "doc.on.doc", inputTypes: [.pdf], minimumInputs: 2
        ) { inputs, _ in
            try [PDFToolJobs.combine(inputs)]
        },
        FolioTool(
            id: "pdf.imagesToPDF", title: "Images to PDF", subtitle: "One page per image",
            symbol: "photo.on.rectangle", inputTypes: [.image]
        ) { inputs, _ in
            try [PDFToolJobs.imagesToPDF(inputs)]
        },
        FolioTool(
            id: "pdf.toImages", title: "PDF to Images", subtitle: "Save every page as a picture",
            symbol: "photo.stack", inputTypes: [.pdf],
            options: [
                .init(id: "format", label: "Format", choices: [("png", "PNG"), ("jpeg", "JPEG")], defaultValue: "png"),
                .init(
                    id: "dpi", label: "Resolution", choices: [("72", "72 dpi (screen)"), ("150", "150 dpi"), ("300", "300 dpi (print)")],
                    defaultValue: "150"),
            ]
        ) { inputs, options in
            try inputs.flatMap {
                try PDFToolJobs.toImages($0, format: options["format"] ?? "png", dpi: Double(options["dpi"] ?? "") ?? 150)
            }
        },
        FolioTool(
            id: "pdf.split", title: "Split PDF", subtitle: "One PDF per page",
            symbol: "rectangle.split.3x1", inputTypes: [.pdf]
        ) { inputs, _ in
            try inputs.flatMap(PDFToolJobs.split)
        },
        FolioTool(
            id: "pdf.rotate", title: "Rotate PDF", subtitle: "Turn every page",
            symbol: "rotate.right", inputTypes: [.pdf],
            options: [
                .init(
                    id: "degrees", label: "Rotate", choices: [("90", "90° right"), ("-90", "90° left"), ("180", "180°")], defaultValue: "90"
                )
            ]
        ) { inputs, options in
            let degrees = Int(options["degrees"] ?? "") ?? 90
            return try inputs.map { try PDFToolJobs.transform($0, suffix: "rotated") { PDFOperations.rotateAll($0, by: degrees) } }
        },
        FolioTool(
            id: "pdf.extractPages", title: "Extract Pages", subtitle: "Save chosen pages, like 1-3, 7, as a new PDF",
            symbol: "doc.badge.ellipsis", inputTypes: [.pdf],
            options: [.text(id: "pages", label: "Pages (for example 1-3, 7)", defaultValue: "1")]
        ) { inputs, options in
            let ranges = options["pages"] ?? "1"
            return try await Background.run { try inputs.map { try PDFToolJobs.extractPages($0, ranges: ranges) } }
        },
        FolioTool(
            id: "pdf.removeBlankPages", title: "Remove Blank Pages", subtitle: "Drop empty pages, like the backs of scanned sheets",
            symbol: "doc.badge.minus", inputTypes: [.pdf]
        ) { inputs, _ in
            try await Background.run { try PDFToolJobs.removeBlankPages(inputs) }
        },
        FolioTool(
            id: "pdf.compress", title: "Compress PDF", subtitle: "Smaller file, images recompressed",
            symbol: "arrow.down.right.and.arrow.up.left", inputTypes: [.pdf]
        ) { inputs, _ in
            try inputs.map(PDFToolJobs.compress)
        },
        FolioTool(
            id: "pdf.extractText", title: "Extract Text", subtitle: "Save the text of a PDF as a .txt file",
            symbol: "text.alignleft", inputTypes: [.pdf]
        ) { inputs, _ in
            try inputs.map(PDFToolJobs.extractText)
        },
        FolioTool(
            id: "pdf.pageNumbers", title: "Add Page Numbers", subtitle: "“1 of 12” at the bottom of each page",
            symbol: "number", inputTypes: [.pdf]
        ) { inputs, _ in
            try inputs.map { try PDFToolJobs.transform($0, suffix: "numbered", PDFOperations.addPageNumbers) }
        },
        FolioTool(
            id: "pdf.watermark", title: "Add Watermark", subtitle: "Diagonal text across every page",
            symbol: "drop", inputTypes: [.pdf],
            options: [
                .init(
                    id: "text", label: "Text",
                    choices: ["CONFIDENTIAL", "DRAFT", "COPY", "SAMPLE", "DO NOT COPY"].map { ($0, $0.capitalized) },
                    defaultValue: "CONFIDENTIAL"
                )
            ]
        ) { inputs, options in
            let text = options["text"] ?? "CONFIDENTIAL"
            return try inputs.map { try PDFToolJobs.transform($0, suffix: "watermarked") { PDFOperations.addWatermark($0, text: text) } }
        },
        FolioTool(
            id: "pdf.unlock", title: "Remove Password", subtitle: "Save a copy with no password or restrictions",
            symbol: "lock.open", inputTypes: [.pdf],
            options: [.secret(id: "password", label: "Password"), .secret(id: "owner_password", label: "Owner password (if it has one)")]
        ) { inputs, options in
            let (password, owner) = (options["password"], options["owner_password"])
            return try await Background.run { try inputs.map { try PDFToolJobs.unlock($0, password: password, owner: owner) } }
        },
        FolioTool(
            id: "pdf.protect", title: "Protect with Password", subtitle: "Save a copy that needs a password to open",
            symbol: "lock", inputTypes: [.pdf],
            options: [
                .secret(id: "password", label: "Password"),
                .init(
                    id: "permissions", label: "Allow",
                    choices: PDFSecurity.Permissions.allCases.map { ($0.rawValue, $0.title) }, defaultValue: "all"),
                .secret(id: "owner_password", label: "Owner password (optional)"),
            ]
        ) { inputs, options in
            let permissions = PDFSecurity.Permissions(rawValue: options["permissions"] ?? "") ?? .all
            let password = options["password"] ?? "", owner = options["owner_password"]
            return try await Background.run {
                try inputs.map { try PDFToolJobs.protect($0, password: password, owner: owner, permissions: permissions) }
            }
        },
        FolioTool(
            id: "pdf.redact", title: "Find and Redact", subtitle: "Remove emails, phone numbers and other patterns for good",
            symbol: "eye.slash", inputTypes: [.pdf],
            options: [
                .text(id: "patterns", label: "Find (email, phone, date, address, link, ssn, card)", defaultValue: "email,phone"),
                .text(id: "regex", label: "Also find (regular expression)"),
                .init(id: "searchable", label: "Keep other text searchable", choices: [("yes", "Yes"), ("no", "No")], defaultValue: "yes"),
            ],
            report: { inputs, options in
                let (kinds, regex) = (try RedactionFinder.kinds(options["patterns"] ?? ""), options["regex"])
                return try await Background.run {
                    let reports = try inputs.map { input in
                        RedactionFinder.report(
                            try RedactionFinder.find(in: try PDFOperations.load(input), kinds: kinds, regex: regex), file: input.path)
                    }
                    return reports.count == 1 ? reports[0] : "[" + reports.joined(separator: ",") + "]"
                }
            }
        ) { inputs, options in
            let (kinds, regex) = (try RedactionFinder.kinds(options["patterns"] ?? ""), options["regex"])
            var outputs: [URL] = []
            for input in inputs {
                outputs.append(
                    try await PDFToolJobs.redact(input, kinds: kinds, regex: regex, searchable: options["searchable"] != "no"))
            }
            return outputs
        },
        FolioTool(
            id: "pdf.stamp", title: "Headers and Footers",
            subtitle: "Page numbers, dates and Bates numbers that continue across files",
            symbol: "textformat.123", inputTypes: [.pdf],
            options: PageStamper.Slot.allCases.map { slot in
                .text(id: slot.rawValue, label: slot.title, defaultValue: slot == .bottomCenter ? "Page {page} of {pages}" : "")
            } + [
                .init(
                    id: "size", label: "Text size", choices: [("8", "8 pt"), ("9", "9 pt"), ("10", "10 pt"), ("12", "12 pt")],
                    defaultValue: "9")
            ]
        ) { inputs, options in
            var layout = PageStamper.Layout(fontSize: CGFloat(Double(options["size"] ?? "") ?? 9))
            for slot in PageStamper.Slot.allCases { layout.texts[slot] = options[slot.rawValue] }
            let finished = layout
            return try await Background.run { try PDFToolJobs.stamp(inputs, layout: finished) }
        },
        FolioTool(
            id: "pdf.compare", title: "Compare PDFs", subtitle: "What changed between two versions, in words and on the page",
            symbol: "doc.on.doc.fill", inputTypes: [.pdf], minimumInputs: 2, readOnly: true,
            report: { inputs, _ in try await Background.run { try PDFToolJobs.comparison(inputs).result.json } }
        ) { inputs, _ in
            // In the app: a copy of the revision with the changes marked, for review.
            try await Background.run { [try PDFToolJobs.changesPDF(inputs)] }
        },
        FolioTool(
            id: "pdf.scan", title: "Scan to PDF", subtitle: "Photos of documents to one flat, searchable PDF",
            symbol: "doc.viewfinder", inputTypes: [.image],
            options: [
                .init(id: "filter", label: "Look", choices: Scanner.Filter.allCases.map { ($0.rawValue, $0.title) }, defaultValue: "color")
            ]
        ) { inputs, options in
            [try await PDFToolJobs.scan(inputs, filter: Scanner.Filter(rawValue: options["filter"] ?? "") ?? .color)]
        },
    ]
}

/// The file-level halves of the tools: read inputs, write outputs. Separate from
/// `PDFTools.all` so tests can call them with URLs directly.
nonisolated enum PDFToolJobs {
    static func combine(_ inputs: [URL]) throws -> URL {
        let combined = PDFOperations.combine(try inputs.map(PDFOperations.load))
        return try write(combined, nextTo: inputs[0], name: "Combined")
    }

    static func imagesToPDF(_ inputs: [URL]) throws -> URL {
        let images = inputs.compactMap(PageFactory.image(at:))
        guard !images.isEmpty else { throw FolioError("None of the chosen files could be read as an image.") }
        let name = inputs.count == 1 ? inputs[0].deletingPathExtension().lastPathComponent : "Images"
        return try write(PDFOperations.document(fromImages: images), nextTo: inputs[0], name: name)
    }

    static func toImages(_ input: URL, format: String, dpi: Double) throws -> [URL] {
        let document = try PDFOperations.load(input)
        let type: UTType = format == "jpeg" ? .jpeg : .png
        let base = input.deletingPathExtension().lastPathComponent
        return try (0..<document.pageCount).compactMap { index in
            guard let page = document.page(at: index),
                let image = Rasterizer.displayImage(page, scale: dpi / 72),
                let data = Rasterizer.encode(image, as: type)
            else { return nil }
            let url = FolioTool.outputURL(nextTo: input, name: "\(base) page \(index + 1)", ext: type.preferredFilenameExtension ?? format)
            try data.write(to: url, options: .atomic)
            return url
        }
    }

    static func split(_ input: URL) throws -> [URL] {
        let base = input.deletingPathExtension().lastPathComponent
        return try PDFOperations.split(try PDFOperations.load(input)).enumerated().map { index, page in
            try write(page, nextTo: input, name: "\(base) page \(index + 1)")
        }
    }

    /// The pages `ranges` names ("1-3, 7"), in that order, as a new PDF.
    static func extractPages(_ input: URL, ranges: String) throws -> URL {
        let document = try PDFOperations.load(input)
        guard let indices = PageRanges.parse(ranges, pageCount: document.pageCount) else {
            throw FolioError(
                "“\(ranges)” isn’t a list of pages in “\(input.lastPathComponent)”, which has \(document.pageCount). Try 1-3, 7.")
        }
        let label = ranges.replacingOccurrences(of: " ", with: "")
        return try write(
            PDFOperations.extract(indices, from: document), nextTo: input,
            name: "\(input.deletingPathExtension().lastPathComponent) pages \(label)")
    }

    /// Copies without blank pages. Files with none are skipped; if no file has any, says so.
    static func removeBlankPages(_ inputs: [URL]) throws -> [URL] {
        var outputs: [URL] = []
        for input in inputs {
            let document = try PDFOperations.load(input)
            let keep = (0..<document.pageCount).filter { index in
                document.page(at: index).map { !PDFOperations.isBlank($0) } ?? false
            }
            guard keep.count < document.pageCount else { continue }
            guard !keep.isEmpty else { throw FolioError("Every page of “\(input.lastPathComponent)” is blank.") }
            outputs.append(
                try write(
                    PDFOperations.extract(keep, from: document), nextTo: input,
                    name: "\(input.deletingPathExtension().lastPathComponent) no blank pages"))
        }
        guard !outputs.isEmpty else {
            throw FolioError(
                inputs.count == 1 ? "“\(inputs[0].lastPathComponent)” has no blank pages." : "None of these PDFs have blank pages.")
        }
        return outputs
    }

    static func compress(_ input: URL) throws -> URL {
        let data = try PDFOperations.compressedData(try PDFOperations.load(input))
        return try write(data, nextTo: input, name: "\(input.deletingPathExtension().lastPathComponent) compressed", ext: "pdf")
    }

    static func extractText(_ input: URL) throws -> URL {
        let text = PDFOperations.text(of: try PDFOperations.load(input))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FolioError(
                "“\(input.lastPathComponent)” has no text. If it's a scan, open it in Folio and choose PDF › Recognize Text first.")
        }
        return try write(Data(text.utf8), nextTo: input, name: input.deletingPathExtension().lastPathComponent, ext: "txt")
    }

    /// "<name> unlocked.pdf": no password, no restrictions, every page kept.
    /// The owner password, when the file has a separate one, also opens it.
    static func unlock(_ input: URL, password: String?, owner: String? = nil) throws -> URL {
        let open = [password, owner].compactMap { $0 }.first { !$0.isEmpty }
        let document = try PDFSecurity.open(input, password: open)
        try PDFSecurity.grantOwnerAccess(document, ownerPassword: owner, name: input.lastPathComponent)
        let pages = document.pageCount
        let plain = try PDFSecurity.unprotected(document, name: input.lastPathComponent)
        let data = try PDFOperations.data(plain)
        guard let reopened = PDFDocument(data: data), !reopened.isEncrypted, reopened.pageCount == pages else {
            throw FolioError("Folio couldn't verify the unlocked copy of “\(input.lastPathComponent)”.")
        }
        return try write(data, nextTo: input, name: "\(input.deletingPathExtension().lastPathComponent) unlocked", ext: "pdf")
    }

    /// "<name> protected.pdf", verified by reopening it with `password`.
    static func protect(_ input: URL, password: String, owner: String?, permissions: PDFSecurity.Permissions) throws -> URL {
        guard !password.isEmpty else {
            throw FolioError("Protect with Password needs a password. Agents and the CLI read it from FOLIO_PASSWORD or --password-stdin.")
        }
        let document = try PDFOperations.load(input)
        let data = try PDFSecurity.protectedData(document, password: password, ownerPassword: owner, permissions: permissions)
        return try write(data, nextTo: input, name: "\(input.deletingPathExtension().lastPathComponent) protected", ext: "pdf")
    }

    /// "<name> redacted.pdf": every match removed, optionally OCR'd again, and verified so
    /// none of the matched text can be read from the output.
    static func redact(_ input: URL, kinds: Set<RedactionFinder.Kind>, regex: String?, searchable: Bool) async throws -> URL {
        let (box, matches, redacted) = try await Background.run {
            let document = try PDFOperations.load(input)
            let matches = try RedactionFinder.find(in: document, kinds: kinds, regex: regex)
            let original = Dictionary(uniqueKeysWithValues: Set(matches.map(\.page)).map { ($0, document.page(at: $0)?.string ?? "") })
            let pages = try RedactionFinder.redactedPages(document, matches: matches)
            return (Unchecked(value: document), matches, Unchecked(value: (pages, original)))
        }
        guard !matches.isEmpty else { throw FolioError("Nothing in “\(input.lastPathComponent)” matched, so there's nothing to redact.") }
        var pages = redacted.value.0
        let original = redacted.value.1
        if searchable {
            for (index, page) in pages { pages[index] = try await TextRecognizer.searchable(page) }
        }
        let finished = Unchecked(value: pages)
        return try await Background.run {
            let document = box.value
            for (index, page) in finished.value {
                document.removePage(at: index)
                document.insert(page, at: index)
            }
            RedactionFinder.scrubMetadata(document, matches: matches)
            let data = try PDFOperations.data(document)
            guard let reopened = PDFDocument(data: data) else { throw FolioError("Folio couldn't write the redacted PDF.") }
            try RedactionFinder.verify(reopened, removed: matches, original: original)
            return try write(data, nextTo: input, name: "\(input.deletingPathExtension().lastPathComponent) redacted", ext: "pdf")
        }
    }

    /// "<name> stamped.pdf" for each input, numbered as one set in input order.
    static func stamp(_ inputs: [URL], layout: PageStamper.Layout) throws -> [URL] {
        guard !layout.isEmpty else { throw FolioError("Type a header or footer first.") }
        let documents = try inputs.map(PDFOperations.load)
        let names = inputs.map { $0.deletingPathExtension().lastPathComponent }
        PDFOperations.addHeaders(documents, names: names, layout: layout)
        return try zip(documents, inputs).map { document, input in
            try write(document, nextTo: input, name: "\(input.deletingPathExtension().lastPathComponent) stamped")
        }
    }

    /// The first input is the original, the second the revision.
    static func comparison(_ inputs: [URL]) throws -> (original: PDFDocument, revision: PDFDocument, result: PDFComparer.Result) {
        guard inputs.count == 2 else { throw FolioError("Compare PDFs takes exactly two files: the original, then the revision.") }
        let original = try PDFOperations.load(inputs[0]), revision = try PDFOperations.load(inputs[1])
        return (original, revision, PDFComparer.compare(original, revision))
    }

    /// "<revision> changes.pdf" next to the revision.
    static func changesPDF(_ inputs: [URL]) throws -> URL {
        let (original, revision, result) = try comparison(inputs)
        let marked = PDFComparer.changesDocument(original: original, revision: revision, result: result)
        return try write(marked, nextTo: inputs[1], name: "\(inputs[1].deletingPathExtension().lastPathComponent) changes")
    }

    /// "<image> scan.pdf" (or "Scan.pdf" for several images): one page per image, in order.
    static func scan(_ inputs: [URL], filter: Scanner.Filter) async throws -> URL {
        let document = Unchecked(value: try await Scanner.document(from: inputs, filter: filter))
        let name = inputs.count == 1 ? "\(inputs[0].deletingPathExtension().lastPathComponent) scan" : "Scan"
        return try await Background.run { try write(document.value, nextTo: inputs[0], name: name) }
    }

    /// Loads `input`, applies `change`, writes "<name> <suffix>.pdf".
    static func transform(_ input: URL, suffix: String, _ change: (PDFDocument) -> Void) throws -> URL {
        let document = try PDFOperations.load(input)
        change(document)
        return try write(document, nextTo: input, name: "\(input.deletingPathExtension().lastPathComponent) \(suffix)")
    }

    private static func write(_ document: PDFDocument, nextTo input: URL, name: String) throws -> URL {
        try write(try PDFOperations.data(document), nextTo: input, name: name, ext: "pdf")
    }

    private static func write(_ data: Data, nextTo input: URL, name: String, ext: String) throws -> URL {
        let url = FolioTool.outputURL(nextTo: input, name: name, ext: ext)
        try data.write(to: url, options: .atomic)
        return url
    }
}
