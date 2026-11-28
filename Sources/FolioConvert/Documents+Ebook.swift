import AppKit
import FolioDocs
import Foundation

/// EPUB as a source: the spine, chapter by chapter, through the locked-down HTML importer
/// into one attributed string, then any document target. EPUB as a target needs no code here:
/// `DocumentCodec` writes it, so it rides the shared document path.
nonisolated enum EbookConverter: FamilyConverter {
    static let family: Format.Family = .document

    static func targets(from source: Format) -> [Target] {
        guard source == .epub else { return [] }
        return DocumentFamilyConverter.outputs.filter { $0 != .epub }.map { DocumentFamilyConverter.target(from: .epub, to: $0) }
    }

    static func convert(_ job: Job) async throws -> Outcome {
        let data = try DocumentFamilyConverter.readInput(job.input)
        let title = Format.stem(of: job.input)
        let target = job.target
        let produced = try await DocumentFamilyConverter.onMain(true, app: target == .pdf) {
            let (text, attributes) = try book(data, title: title)
            return try DocumentFamilyConverter.render(text, attributes: attributes, to: target)
        }
        job.progress(0.8)
        let pair = DocumentFamilyConverter.target(from: .epub, to: target)
        return try await DocumentFamilyConverter.deliver(produced, job: job, fidelity: pair.fidelity, drops: pair.drops)
    }

    static func inspect(_ url: URL, format: Format) async throws -> [String: JSONValue] {
        let data = try DocumentFamilyConverter.readInput(url)
        if EPUB.isProtected(data) { throw protected }
        let book = try parse(data)
        let words = try await DocumentFamilyConverter.onMain(true) {
            try Self.book(data, title: "").text.string.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        }
        var meta: [String: JSONValue] = ["chapters": .int(Int64(book.chapters.count)), "words": .int(Int64(words))]
        if let title = book.title { meta["title"] = .string(title) }
        if let author = book.author { meta["author"] = .string(author) }
        if let language = book.language { meta["language"] = .string(language) }
        return meta
    }

    static func extract(_ url: URL, format: Format, as kind: ExtractKind, options: ExtractOptions) async throws -> String {
        let data = try DocumentFamilyConverter.readInput(url)
        return try await DocumentFamilyConverter.onMain(true) {
            let text = try book(data, title: "").text
            return kind == .markdown ? Markdown.string(from: text) : DocumentFamilyConverter.plain(text)
        }
    }

    static let protected = ConvertError(.encrypted, "This book is DRM-protected, so Folio can't read it.")

    static func parse(_ data: Data) throws -> EPUB.Book {
        do { return try EPUB.read(data) } catch { throw ConvertError(.corruptInput, error.localizedDescription) }
    }

    /// The whole book as one attributed string. Main actor only (the HTML importer is WebKit).
    static func book(_ data: Data, title: String) throws -> (text: NSMutableAttributedString, attributes: DocumentCodec.Attributes) {
        if EPUB.isProtected(data) { throw protected }
        let book = try parse(data)
        let text = NSMutableAttributedString()
        for chapter in book.chapters {
            let html = #"<html><head><meta charset="utf-8"></head><body>"# + chapter + "</body></html>"
            let part = try DocumentFamilyConverter.importHTML(Data(html.utf8))
            if text.length > 0, !text.string.hasSuffix("\n") { text.append(NSAttributedString(string: "\n")) }
            text.append(part)
        }
        var attributes: DocumentCodec.Attributes = [.title: book.title ?? title]
        if let author = book.author { attributes[.author] = author }
        return (text, attributes)
    }
}
