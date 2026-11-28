import AppKit
import FolioCode
import FolioDocs
public import Foundation
import PDFKit

/// Documents conversions, built on the Cocoa text system and Folio's Markdown renderer.
///
/// Word, RTF and OpenDocument import and export run on any thread. The HTML importer
/// (WebKit-backed) and AppKit printing (PDF) need the main thread, so only those jobs hop.
public nonisolated enum DocumentFamilyConverter: FamilyConverter {
    public static let family: Format.Family = .document

    static let sources: [Format] = [.docx, .doc, .rtf, .odt, .html, .md, .txt, .rtfd, .webarchive]
    static let outputs: [Format] = [.pdf, .docx, .rtf, .odt, .html, .md, .txt, .rtfd, .webarchive, .epub]
    /// What the Cocoa text system doesn't read from Word and OpenDocument files.
    static let wordDrops = ["headers and footers", "footnotes", "comments", "tracked changes"]

    /// Formats the Cocoa text system can't read or write: their own converters handle them.
    static func delegate(_ format: Format) -> (any FamilyConverter.Type)? {
        switch format {
        case .epub: EbookConverter.self
        case .eml, .mbox: MailConverter.self
        case .pptx: SlidesConverter.self
        case .pages, .key, .numbers: IWorkConverter.self
        default: nil
        }
    }

    public static func targets(from source: Format) -> [Target] {
        if let delegate = delegate(source) { return delegate.targets(from: source) }
        guard sources.contains(source) else { return [] }
        return outputs.filter { $0 != source }.map { target(from: source, to: $0) }
    }

    static func target(from source: Format, to target: Format) -> Target {
        let lost: [String] =
            switch source {
            case .docx, .odt: wordDrops
            case .html, .webarchive: ["scripts", "remote images"]
            case .epub: ["book styles that need a reader", "embedded fonts"]
            case .eml, .mbox: ["attachments", "scripts", "remote images"]
            default: []
            }
        switch (source, target) {
        case (.txt, .md):
            return Target(to: target, fidelity: .lossless, losslessAvailable: true, notes: "Plain text is already valid Markdown.")
        case (.md, .txt):
            return Target(
                to: target, fidelity: .contentOnly, losslessAvailable: true, drops: ["Markdown formatting"],
                notes: "Quality lossless keeps the Markdown source unchanged.")
        case (_, .epub):
            return Target(
                to: target, fidelity: .contentOnly, losslessAvailable: false, drops: ["page layout", "images"] + lost,
                notes: "One chapter per Title or Heading 1.")
        case (_, .md):
            return Target(to: target, fidelity: .contentOnly, losslessAvailable: false, drops: ["page layout", "fonts", "colours"] + lost)
        case (_, .txt):
            return Target(to: target, fidelity: .contentOnly, losslessAvailable: false, drops: ["formatting", "images"] + lost)
        default:
            return Target(to: target, fidelity: .visuallyLossless, losslessAvailable: false, drops: lost)
        }
    }

    public static func convert(_ job: Job) async throws -> Outcome {
        // EPUB as a target goes through the shared path below (DocumentCodec writes it).
        if let delegate = delegate(job.source) { return try await delegate.convert(job) }
        let pair = target(from: job.source, to: job.target)
        // Text is already Markdown, and lossless Markdown → text means "keep the source".
        if (job.source, job.target) == (.txt, .md) || ((job.source, job.target) == (.md, .txt) && job.quality == .lossless) {
            try FileManager.default.copyItem(at: job.input, to: job.output)
            let same = job.verify ? try Data(contentsOf: job.input) == Data(contentsOf: job.output) : nil
            return Outcome(
                fidelity: .lossless, method: "copy",
                verification: same.map { Verification(passed: $0, checks: ["opens", $0 ? "bytes identical" : "bytes differ"]) })
        }

        let data = try readInput(job.input)
        let title = job.input.deletingPathExtension().lastPathComponent
        let (source, target) = (job.source, job.target)
        let produced = try await onMain(needsMain(source, target), app: target == .pdf) {
            try produce(data, from: source, to: target, title: title)
        }
        job.progress(0.8)
        return try await deliver(produced, job: job, fidelity: pair.fidelity, drops: pair.drops)
    }

    /// Writes `produced` to the job output (RTFD as a package folder), verifies it when asked,
    /// and reports. Shared by the ebook and mail converters.
    static func deliver(_ produced: Produced, job: Job, fidelity: Fidelity, drops: [String]) async throws -> Outcome {
        let target = job.target
        if target == .rtfd {
            guard let wrapper = FileWrapper(serializedRepresentation: produced.data) else {
                throw ConvertError(.internal, "Folio couldn't write the RTFD package.")
            }
            try wrapper.write(to: job.output, options: [], originalContentsURL: nil)
        } else {
            try produced.data.write(to: job.output)
        }

        var verification: Verification?
        if job.verify {
            let written = try readInput(job.output)
            let text = try await onMain(readsOnMain(target)) { try plainText(of: written, as: target) }
            verification = compare(produced.reference, text)
        }
        var details: [String: JSONValue] = [:]
        if let pages = produced.pages { details["pages"] = .int(Int64(pages)) }
        return Outcome(
            fidelity: fidelity, method: target == .pdf ? "render" : "convert", details: details, dropped: drops,
            warnings: produced.warnings, verification: verification)
    }

    public static func inspect(_ url: URL, format: Format) async throws -> [String: JSONValue] {
        if let delegate = delegate(format) { return try await delegate.inspect(url, format: format) }
        let data = try readInput(url)
        return try await onMain(readsOnMain(format)) {
            let (text, attributes) = try read(data, as: format)
            let string = text.string
            var meta: [String: JSONValue] = [
                "words": .int(Int64(string.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count)),
                "characters": .int(Int64(string.count)),
                "has_tables": .bool(hasTables(text)),
                "has_images": .bool(hasAttachments(text)),
            ]
            if let title = (attributes[.title] as? String).flatMap({ $0.isEmpty ? nil : $0 }) ?? markdownTitle(data, format) {
                meta["title"] = .string(title)
            }
            return meta
        }
    }

    public static func extract(_ url: URL, format: Format, as kind: ExtractKind, options: ExtractOptions) async throws -> String {
        if let delegate = delegate(format) { return try await delegate.extract(url, format: format, as: kind, options: options) }
        let data = try readInput(url)
        if format == .md || format == .txt { return decode(data) }
        return try await onMain(readsOnMain(format)) {
            let (text, _) = try read(data, as: format)
            return kind == .markdown ? Markdown.string(from: text) : plain(text)
        }
    }

    public static func resource(for job: Job) -> Resource { delegate(job.source)?.resource(for: job) ?? .cpu }

    // MARK: Producing

    struct Produced: Sendable {
        var data: Data
        /// The text the output should hold, for verification.
        var reference: String
        var pages: Int?
        var warnings: [String] = []
    }

    /// HTML import (WebKit) and printing run on the main thread; everything else on any thread.
    static func needsMain(_ source: Format, _ target: Format) -> Bool {
        readsOnMain(source) || target == .pdf || target == .webarchive || (source == .md && [.html, .docx].contains(target))
    }

    /// Formats whose reader is the WebKit-backed HTML importer (EPUB chapters are HTML too).
    static func readsOnMain(_ format: Format) -> Bool { [.html, .webarchive, .epub].contains(format) }

    /// Runs on the main actor when `main` (after `produce` and friends checked their thread needs).
    static func produce(_ data: Data, from source: Format, to target: Format, title: String) throws -> Produced {
        // Markdown to HTML, PDF and Word goes through Folio's own renderer, as the editor's exports do.
        if source == .md, [.html, .pdf, .docx].contains(target) {
            let markdown = decode(data)
            let rendered = HTMLPage.document(body: MarkdownRenderer.render(markdown), title: title)
            if target == .html {
                let text = try importHTML(Data(rendered.utf8))
                return Produced(data: Data(rendered.utf8), reference: plain(text))
            }
            // The HTML importer drops form controls, so task boxes become characters.
            let body = MarkdownRenderer.render(markdown)
                .replacingOccurrences(of: "<input type=\"checkbox\" disabled checked>", with: "☑")
                .replacingOccurrences(of: "<input type=\"checkbox\" disabled>", with: "☐")
            let text = try importHTML(Data(HTMLPage.document(body: body, title: title, appearance: .light).utf8))
            let reference = plain(text)
            if target == .pdf {
                let pdf = try MainActor.assumeIsolated { try PrintSupport.pdf(from: text, title: title) }
                return Produced(data: pdf, reference: reference, pages: pageCount(pdf))
            }
            let docx = try text.data(
                from: NSRange(location: 0, length: text.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML, .title: title])
            return Produced(data: docx, reference: reference)
        }

        let (text, original) = try read(data, as: source)
        var attributes = original
        if (attributes[.title] as? String)?.isEmpty ?? true { attributes[.title] = title }
        return try render(text, attributes: attributes, to: target)
    }

    /// Writes an attributed string as `target`. Runs on the main actor for PDF.
    static func render(_ text: NSMutableAttributedString, attributes: DocumentCodec.Attributes, to target: Format) throws -> Produced {
        let page = PageSetup(attributes: attributes)
        let reference = plain(text)
        if target == .pdf {
            // PDF jobs already run on the main actor (needsMain), so the text never leaves it.
            nonisolated(unsafe) let mainText = text
            let pdf = try MainActor.assumeIsolated { try PDFRenderer.pdf(mainText, page: page) }
            return Produced(data: pdf, reference: reference, pages: pageCount(pdf))
        }
        if target == .rtfd {
            // Flat RTFD (a serialized package); `deliver` writes it out as the folder.
            let attrs = attributes.merging(page.attributes) { $1 }.merging([.documentType: NSAttributedString.DocumentType.rtfd]) { $1 }
            guard let data = text.rtfd(from: NSRange(location: 0, length: text.length), documentAttributes: attrs) else {
                throw ConvertError(.internal, "Folio couldn't encode this document as RTFD.")
            }
            return Produced(data: data, reference: reference)
        }
        guard let format = DocFormat(rawValue: target.rawValue) else {
            throw ConvertError(.unsupportedPair, "Folio can't write \(target.title) documents.")
        }
        do {
            return Produced(data: try DocumentCodec.data(text, attributes: attributes, page: page, as: format), reference: reference)
        } catch {
            throw ConvertError(.internal, error.localizedDescription)
        }
    }

    /// Parses `data` as `format`. HTML has its remote resources removed first.
    static func read(_ data: Data, as format: Format) throws -> (text: NSMutableAttributedString, attributes: DocumentCodec.Attributes) {
        guard let docFormat = DocFormat(rawValue: format.rawValue) else {
            throw ConvertError(.unsupportedInput, "Folio can't read \(format.title) files as documents.")
        }
        do {
            return try DocumentCodec.read(format == .html ? Data(HTMLLockdown.lockedDown(decode(data)).utf8) : data, as: docFormat)
        } catch {
            throw ConvertError(.corruptInput, error.localizedDescription)
        }
    }

    static func importHTML(_ html: Data) throws -> NSMutableAttributedString { try read(html, as: .html).text }

    // MARK: Verification

    static func plainText(of data: Data, as format: Format) throws -> String {
        switch format {
        case .pdf:
            guard let document = PDFDocument(data: data) else { throw ConvertError(.verificationFailed, "The PDF doesn't open.") }
            return document.string ?? ""
        case .md: return plain(Markdown.attributedString(from: decode(data)))
        case .txt: return decode(data)
        case .epub: return plain(try EbookConverter.book(data, title: "").text)
        default: return plain(try read(data, as: format).text)
        }
    }

    /// Text identical once whitespace (which layout changes freely) is ignored.
    static func compare(_ expected: String, _ actual: String) -> Verification {
        let a = normalized(expected), b = normalized(actual)
        let passed = a == b
        return Verification(
            passed: passed, checks: ["opens", passed ? "text identical (ignoring whitespace)" : "text differs"],
            metrics: ["characters": Double(a.count), "output_characters": Double(b.count)])
    }

    static func normalized(_ s: String) -> String {
        // NFKC folds ligatures PDF text extraction can produce ("ﬁ" → "fi").
        String(
            String.UnicodeScalarView(
                s.precomposedStringWithCompatibilityMapping.unicodeScalars.filter {
                    !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "\u{FFFC}" && $0 != "\u{200B}"
                }))
    }

    // MARK: Helpers

    /// Plain text with list markers spelled out, as Folio's .txt export writes it.
    static func plain(_ text: NSAttributedString) -> String {
        (try? DocumentCodec.data(text, page: PageSetup(), as: .txt)).map(decode) ?? text.string
    }

    static func hasTables(_ text: NSAttributedString) -> Bool {
        var found = false
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if let style = value as? NSParagraphStyle, style.textBlocks.contains(where: { $0 is NSTextTableBlock }) {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    static func hasAttachments(_ text: NSAttributedString) -> Bool {
        var found = false
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// A Markdown file's first `# Heading`.
    static func markdownTitle(_ data: Data, _ format: Format) -> String? {
        guard format == .md else { return nil }
        return decode(data).split(separator: "\n", omittingEmptySubsequences: true).lazy
            .first { $0.hasPrefix("# ") }
            .map { $0.dropFirst(2).trimmingCharacters(in: .whitespaces) }
    }

    static func pageCount(_ pdf: Data) -> Int? {
        CGDataProvider(data: pdf as CFData).flatMap(CGPDFDocument.init)?.numberOfPages
    }

    /// The file bytes; a package folder (RTFD) comes back serialized, as Cocoa reads it.
    static func readInput(_ url: URL) throws -> Data {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            guard let data = (try? FileWrapper(url: url))?.serializedRepresentation else {
                throw ConvertError(.notFound, "Couldn't read \(url.lastPathComponent).")
            }
            return data
        }
        do { return try Data(contentsOf: url, options: .mappedIfSafe) } catch {
            throw ConvertError(.notFound, "Couldn't read \(url.lastPathComponent).")
        }
    }

    /// UTF-8 when valid, otherwise Windows Latin 1 (what most legacy text files are).
    static func decode(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    /// Runs `body` on the main actor when `main` is set, otherwise on a GCD thread (never the
    /// Swift concurrency pool: parsing and encoding block). `app` makes sure an `NSApplication`
    /// exists first: AppKit printing expects one, and the `folio` CLI never creates it.
    static func onMain<T: Sendable>(_ main: Bool, app: Bool = false, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        guard main else { return try await offPool(body) }
        return try await MainActor.run {
            if app, NSApp == nil { NSApplication.shared.setActivationPolicy(.prohibited) }
            return try body()
        }
    }
}
