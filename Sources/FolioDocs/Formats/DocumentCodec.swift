public import AppKit
import FolioKit

/// Reads and writes every non-PDF format as pure functions of bytes, so the document,
/// export and the conversion tools share one tested implementation and can run off
/// the main thread. (PDF needs AppKit's printing system; see `PDFRenderer`.)
public nonisolated enum DocumentCodec {
    public typealias Attributes = [NSAttributedString.DocumentAttributeKey: Any]

    /// Parses a file in `format`. Directory wrappers are accepted for RTFD.
    public static func read(
        _ wrapper: FileWrapper, as format: DocFormat
    ) throws -> (text: NSMutableAttributedString, attributes: Attributes) {
        if format == .rtfd, wrapper.isDirectory {
            var attributes: NSDictionary?
            guard let text = NSAttributedString(rtfdFileWrapper: wrapper, documentAttributes: &attributes) else {
                throw FolioError("This RTFD package is damaged or empty.")
            }
            let mutable = NSMutableAttributedString(attributedString: text)
            ListFormatting.normalizeImportedLists(in: mutable)
            return (mutable, attributes as? Attributes ?? [:])
        }
        guard let data = wrapper.regularFileContents else {
            throw FolioError("Folio couldn't read this file's contents.")
        }
        return try read(data, as: format)
    }

    /// Parses bytes in `format`. An empty file opens as an empty document.
    public static func read(_ data: Data, as format: DocFormat) throws -> (text: NSMutableAttributedString, attributes: Attributes) {
        if data.isEmpty { return (NSMutableAttributedString(), [:]) }
        switch format {
        case .md:
            return (NSMutableAttributedString(attributedString: Markdown.attributedString(from: decode(data))), [:])
        case .txt:
            return (NSMutableAttributedString(string: decode(data), attributes: TextStyle.body.attributes()), [:])
        case .epub:
            if EPUB.isProtected(data) { throw FolioError("This book is DRM-protected, so Folio can't read it.") }
            return try book(EPUB.read(data), title: "")
        case .eml, .mbox:
            let messages = format == .mbox ? MIME.split(mbox: data).map(MailMessage.init) : [MailMessage(data)]
            var attributes: Attributes = [:]
            if messages.count == 1, let subject = messages[0].subject { attributes[.title] = subject }
            return (try lockedDownHTML(MailMessage.page(messages)), attributes)
        case .pdf:
            throw FolioError("PDFs open in Folio's PDF editor. To get the text, open the PDF and copy it.")
        default:
            guard let type = format.cocoaType else { throw FolioError("Folio can't read \(format.title) files.") }
            var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: type]
            if format == .html { options[.characterEncoding] = String.Encoding.utf8.rawValue }
            // Every HTML file is untrusted: the importer (WebKit) would otherwise fetch its remote images and styles.
            let data = format == .html ? Data(HTMLLockdown.lockedDown(decode(data)).utf8) : data
            var attributes: NSDictionary?
            let text: NSAttributedString
            do {
                text = try NSAttributedString(data: data, options: options, documentAttributes: &attributes)
            } catch {
                throw FolioError(
                    "This file isn't a readable \(format.title). It may be damaged, password-protected, or saved by a newer app.")
            }
            let mutable = NSMutableAttributedString(attributedString: text)
            if format == .docx { DocxStyles.apply(docx: data, to: mutable) }
            if format == .html || format == .webarchive { stripTextMarkers(mutable) }
            ListFormatting.normalizeImportedLists(in: mutable)
            return (mutable, attributes as? Attributes ?? [:])
        }
    }

    /// Untrusted HTML (a book chapter, a mail body) imported with every remote load blanked,
    /// so reading it never reaches the network. Main thread, like every HTML import.
    public static func lockedDownHTML(_ html: String) throws -> NSMutableAttributedString {
        try read(Data(html.utf8), as: .html).text  // `read` locks HTML down
    }

    /// A whole book, chapter by chapter, as one attributed string.
    public static func book(_ book: EPUB.Book, title: String) throws -> (text: NSMutableAttributedString, attributes: Attributes) {
        let text = NSMutableAttributedString()
        for chapter in book.chapters {
            let part = try lockedDownHTML(#"<html><head><meta charset="utf-8"></head><body>"# + chapter + "</body></html>")
            if text.length > 0, !text.string.hasSuffix("\n") { text.append(NSAttributedString(string: "\n")) }
            text.append(part)
        }
        var attributes: Attributes = [.title: book.title ?? title]
        if let author = book.author { attributes[.author] = author }
        return (text, attributes)
    }

    /// Encodes `text` as `format`. `attributes` are the document attributes read from
    /// the original file (title, author, page setup); they're written back where the
    /// format supports them.
    public static func fileWrapper(
        _ text: NSAttributedString, attributes: Attributes = [:], page: PageSetup, as format: DocFormat
    ) throws -> FileWrapper {
        if format == .rtfd {
            var attrs = attributes.merging(page.attributes) { $1 }
            attrs[.documentType] = NSAttributedString.DocumentType.rtfd
            guard let wrapper = text.rtfdFileWrapper(from: NSRange(location: 0, length: text.length), documentAttributes: attrs) else {
                throw FolioError("Folio couldn't encode this document as RTFD.")
            }
            return wrapper
        }
        return FileWrapper(regularFileWithContents: try data(text, attributes: attributes, page: page, as: format))
    }

    /// Encodes `text` as a single-file `format` (everything except RTFD packages and PDF).
    public static func data(_ text: NSAttributedString, attributes: Attributes = [:], page: PageSetup, as format: DocFormat) throws -> Data
    {
        switch format {
        case .docx:
            return DocxWriter.data(from: text, page: page)
        case .md:
            return Data(Markdown.string(from: text).utf8)
        case .txt:
            return Data(plainText(text).utf8)
        case .epub:
            return try EPUB.data(from: text, title: attributes[.title] as? String ?? "Untitled")
        case .pdf, .rtfd, .eml, .mbox:
            throw FolioError("\(format.title) can't be written as a single file here.")
        default:
            guard let type = format.cocoaType else { throw FolioError("Folio can't write \(format.title) files.") }
            var attrs = attributes.merging(page.attributes) { $1 }
            attrs[.documentType] = type
            if format == .html || format == .webarchive { attrs[.characterEncoding] = String.Encoding.utf8.rawValue }
            do {
                return try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: attrs)
            } catch {
                throw FolioError("Folio couldn't encode this document as \(format.title).")
            }
        }
    }

    /// Plain text with list markers spelled out (they aren't characters on macOS 26+)
    /// and attachments removed.
    static func plainText(_ text: NSAttributedString) -> String {
        let ns = text.string as NSString
        var out = ""
        for range in ListFormatting.paragraphRanges(in: ns) where range.length > 0 {
            var line = ns.substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
            let para = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            if let list = para?.textLists.last, !ListFormatting.markersInContent {
                let indent = String(repeating: "    ", count: max(0, (para?.textLists.count ?? 1) - 1))
                let marker = list.marker(forItemNumber: ListFormatting.itemNumber(at: range.location, in: text))
                line = indent + marker + " " + line
            }
            out += line
        }
        return out
    }

    /// The WebKit importer writes "\t•\t" into each list item even where the system draws
    /// markers itself (macOS 26), which doubles them; this removes the text copy.
    static func stripTextMarkers(_ text: NSMutableAttributedString) {
        guard !ListFormatting.markersInContent else { return }
        let ns = text.string as NSString
        var ranges: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) {
            _, range, _, _ in ranges.append(range)
        }
        for range in ranges.reversed() where range.length > 0 {
            let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let n = ListFormatting.markerLength(
                in: text.string as NSString, at: range.location, isList: !(style?.textLists.isEmpty ?? true))
            if n > 0 { text.deleteCharacters(in: NSRange(location: range.location, length: n)) }
        }
    }

    /// UTF-8 when valid, otherwise Windows Latin 1 (what most legacy .txt files are).
    private static func decode(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }
}
