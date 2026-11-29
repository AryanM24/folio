public import AppKit
import FolioKit

/// EPUB 2 and 3 packages: the reading order out, and a valid EPUB 3 in.
///
/// Reading returns each spine document as raw XHTML with the package images inlined as
/// `data:` URIs and the package's linked stylesheets inlined as `<style>` blocks. It is not sanitized: callers lock it down before the HTML importer sees it,
/// and nothing here ever loads a URL. Package links are resolved inside the ZIP only, and a
/// link that climbs out of the package root is dropped.
public nonisolated enum EPUB {
    public struct Book: Sendable {
        public var title: String?
        public var author: String?
        public var language: String?
        /// Spine documents in reading order: the body markup plus any inline styles.
        public var chapters: [String]
    }

    /// DRM-protected books carry `rights.xml`, or encrypt content with XML Encryption (AES).
    /// Font obfuscation (IDPF and Adobe) is not DRM.
    public static func isProtected(_ zip: Data) -> Bool {
        if ZipArchive.read("META-INF/rights.xml", from: zip) != nil { return true }
        guard let encryption = ZipArchive.read("META-INF/encryption.xml", from: zip) else { return false }
        return matches(#"Algorithm\s*=\s*"([^"]*)""#, in: String(decoding: encryption, as: UTF8.self)).contains {
            $0.contains("xmlenc#aes")
        }
    }

    public static func read(_ zip: Data) throws -> Book {
        guard ZipArchive.paths(in: zip) != nil else { throw FolioError("This EPUB is damaged: it is not a ZIP package.") }
        guard let container = ZipArchive.read("META-INF/container.xml", from: zip),
            let opfPath = matches(#"full-path\s*=\s*"([^"]+)""#, in: String(decoding: container, as: UTF8.self)).first,
            let opfData = ZipArchive.read(opfPath, from: zip)
        else { throw FolioError("This EPUB is damaged: its package file is missing.") }
        let opf = PackageParser(opfData)
        var types: [String: String] = [:]
        for item in opf.manifest.values {
            if let path = ZipArchive.resolve(item.href, from: opfPath) { types[path] = item.mediaType }
        }
        var chapters: [String] = []
        for idref in opf.spine {
            guard let item = opf.manifest[idref], let path = ZipArchive.resolve(item.href, from: opfPath),
                let data = ZipArchive.read(path, from: zip)
            else { continue }
            let html = decode(data)
            let markup = linkedStyles(in: html, chapter: path, zip: zip, types: types) + chapterMarkup(html)
            chapters.append(inlineImages(in: markup, chapter: path, zip: zip, types: types))
        }
        guard !chapters.isEmpty else { throw FolioError("This EPUB has no readable chapters.") }
        return Book(title: opf.title, author: opf.author, language: opf.language, chapters: chapters)
    }

    // MARK: Reading helpers

    /// The body of an (X)HTML document, with its head styles kept in front.
    static func chapterMarkup(_ html: String) -> String {
        let styles = matches(#"(<style\b[^>]*>.*?</style\s*>)"#, in: html).joined()
        let body = matches(#"<body\b[^>]*>(.*)</body\s*>"#, in: html).first ?? html
        return styles + body
    }

    static let linkTag = try! NSRegularExpression(pattern: #"<link\b[^>]*>"#, options: [.caseInsensitive])

    /// The chapter's `<link rel="stylesheet">` files from inside the package, as `<style>`
    /// blocks. Links that leave the package or aren't CSS are dropped; the lockdown later strips
    /// `@import` and any URL in them that could reach the network.
    static func linkedStyles(in html: String, chapter: String, zip: Data, types: [String: String]) -> String {
        let head = matches(#"<head\b[^>]*>(.*?)</head\s*>"#, in: html).first ?? ""
        let ns = head as NSString
        var styles = ""
        for match in linkTag.matches(in: head, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: match.range)
            guard matches(#"\brel\s*=\s*["']([^"']*)["']"#, in: tag).first?.lowercased().contains("stylesheet") == true,
                let href = matches(#"\bhref\s*=\s*["']([^"']*)["']"#, in: tag).first,
                let path = ZipArchive.resolve(href, from: chapter),
                types[path] == "text/css" || path.lowercased().hasSuffix(".css"),
                let css = ZipArchive.read(path, from: zip)
            else { continue }
            // A "</style" inside the sheet would end the block early and let markup through.
            let text = decode(css).replacingOccurrences(of: "</", with: "<\\/")
            styles += "<style>" + text + "</style>"
        }
        return styles
    }

    static let imageReference = try! NSRegularExpression(
        pattern: #"(<(?:img|image)\b[^>]*?\b(?:src|xlink:href|href)\s*=\s*)("[^"]*"|\x27[^\x27]*\x27)"#, options: [.caseInsensitive])

    /// Image references that resolve to an image in the package become `data:` URIs; every
    /// other reference is left for the lockdown to blank.
    static func inlineImages(in html: String, chapter: String, zip: Data, types: [String: String]) -> String {
        let ns = html as NSString
        var out = ""
        var last = 0
        for match in imageReference.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let quoted = ns.substring(with: match.range(at: 2))
            var value = String(quoted.dropFirst().dropLast())
            if let path = ZipArchive.resolve(value, from: chapter), let type = types[path], type.hasPrefix("image/"),
                let bytes = ZipArchive.read(path, from: zip)
            {
                value = "data:\(type);base64,\(bytes.base64EncodedString())"
            }
            out += ns.substring(with: match.range(at: 1)) + "\"" + value.replacingOccurrences(of: "\"", with: "") + "\""
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }

    struct Item: Sendable {
        var href: String
        var mediaType: String
    }

    /// The OPF package document: metadata, manifest and spine. Never resolves entities.
    final class PackageParser: NSObject, XMLParserDelegate {
        var manifest: [String: Item] = [:]
        var spine: [String] = []
        var title: String?, author: String?, language: String?
        private var text = ""

        init(_ data: Data) {
            super.init()
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            parser.parse()
        }

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String] = [:]
        ) {
            text = ""
            switch name.split(separator: ":").last.map(String.init) ?? name {
            case "item":
                if let id = attributes["id"], let href = attributes["href"] {
                    manifest[id] = Item(href: href, mediaType: attributes["media-type"] ?? "")
                }
            case "itemref":
                if let idref = attributes["idref"] { spine.append(idref) }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            switch name {
            case "dc:title": title = title ?? value
            case "dc:creator": author = author ?? value
            case "dc:language": language = language ?? value
            default: break
            }
        }
    }

    // MARK: Writing

    /// An image stored in the package, at `OEBPS/<path>`.
    struct Image {
        var path: String
        var mediaType: String
        var data: Data
    }

    /// An EPUB 3 of `text`, one chapter per Title or Heading 1. Styles come from the Cocoa
    /// HTML writer; images are stored in the package.
    public static func data(from text: NSAttributedString, title: String) throws -> Data {
        var chapters: [(title: String, body: String)] = []
        var images: [Image] = []
        for range in chapterRanges(text) {
            let part = text.attributedSubstring(from: range)
            let firstLine = part.string.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) }
            let heading = firstLine.flatMap { $0.isEmpty ? nil : $0 } ?? title
            chapters.append((heading, try xhtmlBody(part, images: &images)))
        }
        if chapters.isEmpty { chapters = [(title, "<p></p>")] }
        return package(title: title, chapters: chapters, images: images)
    }

    /// The bytes and media type of an image attachment, re-encoded as PNG unless it's
    /// already a type every EPUB reader shows.
    static func imageData(_ attachment: NSTextAttachment) -> (data: Data, mediaType: String, ext: String)? {
        let core: [String: String] = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif"]
        if let wrapper = attachment.fileWrapper, let data = wrapper.regularFileContents {
            let ext = ((wrapper.preferredFilename ?? wrapper.filename ?? "") as NSString).pathExtension.lowercased()
            if let type = core[ext] { return (data, type, ext) }
            if let rep = NSBitmapImageRep(data: data), let png = rep.representation(using: .png, properties: [:]) {
                return (png, "image/png", "png")
            }
        }
        guard let image = attachment.image ?? (attachment.attachmentCell as? NSCell)?.image,
            let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
            let png = rep.representation(using: .png, properties: [:])
        else { return nil }
        return (png, "image/png", "png")
    }

    /// Ranges that each start at a Title or Heading 1 paragraph (the first may not). A heading
    /// opens a new chapter only once the current one has body text, so a title directly
    /// followed by a heading stays together.
    static func chapterRanges(_ text: NSAttributedString) -> [NSRange] {
        let ns = text.string as NSString
        var starts: [Int] = []
        var location = 0
        var bodySinceStart = false
        while location < ns.length {
            let paragraph = ns.paragraphRange(for: NSRange(location: location, length: 0))
            let style = TextStyle.detect(
                font: text.attribute(.font, at: paragraph.location, effectiveRange: nil) as? NSFont,
                paragraph: text.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle)
            let blank = ns.substring(with: paragraph).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isHeading = (style == .title || style == .heading1) && !blank
            if starts.isEmpty || (isHeading && bodySinceStart) {
                starts.append(paragraph.location)
                bodySinceStart = false
            }
            if !isHeading && !blank { bodySinceStart = true }
            location = NSMaxRange(paragraph)
        }
        return starts.enumerated().map { index, start in
            NSRange(location: start, length: (index + 1 < starts.count ? starts[index + 1] : ns.length) - start)
        }
    }

    /// Well-formed XHTML for `part`: the Cocoa HTML writer, tidied by `XMLDocument`. Image
    /// attachments are added to `images` and referenced from where they stood.
    static func xhtmlBody(_ part: NSAttributedString, images: inout [Image]) throws -> String {
        // The writer's own <img> tags point at nothing, so each image becomes a text token
        // first and an <img> of the stored file after tidying.
        let marked = NSMutableAttributedString(attributedString: part)
        let token = "folio-image-\(UUID().uuidString.prefix(8))-"
        var tags: [String: String] = [:]
        marked.enumerateAttribute(.attachment, in: NSRange(location: 0, length: marked.length), options: .reverse) { value, range, _ in
            guard let attachment = value as? NSTextAttachment, let image = imageData(attachment) else { return }
            let path = "images/image-\(images.count + 1).\(image.ext)"
            images.append(Image(path: path, mediaType: image.mediaType, data: image.data))
            let key = token + "\(images.count)."
            tags[key] = #"<img src="\#(path)" alt=""/>"#
            marked.replaceCharacters(in: range, with: NSAttributedString(string: key))
        }
        let html = try DocumentCodec.data(marked, page: PageSetup(), as: .html)
        let document = try XMLDocument(data: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        for image in try document.nodes(forXPath: "//img") { image.detach() }
        // The Cocoa writer puts each marker in the item text ("<tab>•<tab>first"); readers add their own.
        for item in try document.nodes(forXPath: "//li") { stripMarker(item) }
        let styles = try document.nodes(forXPath: "//head/style").map(\.xmlString).joined()
        var body = try document.nodes(forXPath: "//body").first.map { ($0.children ?? []).map(\.xmlString).joined() } ?? ""
        for (key, tag) in tags { body = body.replacingOccurrences(of: key, with: tag) }
        return styles + body
    }

    static let marker = try! NSRegularExpression(pattern: #"^\s*(?:[•◦▪▫‣⁃–*☐☑✓-]|[0-9]+[.)]|[a-zA-Z][.)]|[ivxlcdmIVXLCDM]+[.)])\s*"#)

    /// Drops the tab spans and the one marker the Cocoa writer puts at the start of an item.
    static func stripMarker(_ item: XMLNode) {
        var stripped = false
        while let first = item.children?.first {
            if first.kind == .element, (first as? XMLElement)?.attribute(forName: "class")?.stringValue == "Apple-tab-span" {
                first.detach()
                continue
            }
            guard first.kind == .text, !stripped else { return }
            let text = first.stringValue ?? ""
            let ns = text as NSString
            guard let match = marker.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return }
            stripped = true
            let rest = ns.substring(from: match.range.length)
            if rest.isEmpty { first.detach() } else { first.stringValue = rest; return }
        }
    }

    static func package(title: String, chapters: [(title: String, body: String)], images: [Image] = []) -> Data {
        let id = "urn:uuid:\(UUID().uuidString.lowercased())"
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let modified = formatter.string(from: Date())
        let files = chapters.indices.map { index in "chapter-\(index + 1).xhtml" }
        let container = """
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """
        var items: [String] = []
        var refs: [String] = []
        var links: [String] = []
        var points: [String] = []
        for (index, file) in files.enumerated() {
            let label = escape(chapters[index].title)
            items.append(#"    <item id="c\#(index + 1)" href="\#(file)" media-type="application/xhtml+xml"/>"#)
            refs.append(#"    <itemref idref="c\#(index + 1)"/>"#)
            links.append(#"      <li><a href="\#(file)">\#(label)</a></li>"#)
            points.append(
                #"    <navPoint id="p\#(index + 1)" playOrder="\#(index + 1)"><navLabel><text>\#(label)</text></navLabel>"#
                    + #"<content src="\#(file)"/></navPoint>"#)
        }
        for (index, image) in images.enumerated() {
            items.append(#"    <item id="i\#(index + 1)" href="\#(image.path)" media-type="\#(image.mediaType)"/>"#)
        }
        let opf = """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="book-id">\(id)</dc:identifier>
                <dc:title>\(escape(title))</dc:title>
                <dc:language>en</dc:language>
                <meta property="dcterms:modified">\(modified)</meta>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            \(items.joined(separator: "\n"))
              </manifest>
              <spine toc="ncx">
            \(refs.joined(separator: "\n"))
              </spine>
            </package>
            """
        let navList = links.joined(separator: "\n")
        let nav = page(
            title: title,
            body: #"<nav epub:type="toc" id="toc"><h1>\#(escape(title))</h1>"# + "\n    <ol>\n\(navList)\n    </ol></nav>")
        let ncx = """
            <?xml version="1.0" encoding="UTF-8"?>
            <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
              <head><meta name="dtb:uid" content="\(id)"/></head>
              <docTitle><text>\(escape(title))</text></docTitle>
              <navMap>
            \(points.joined(separator: "\n"))
              </navMap>
            </ncx>
            """
        var entries = [
            ZipArchive.Entry(path: "mimetype", data: Data("application/epub+zip".utf8), stored: true),
            ZipArchive.Entry(path: "META-INF/container.xml", data: Data(container.utf8)),
            ZipArchive.Entry(path: "OEBPS/content.opf", data: Data(opf.utf8)),
            ZipArchive.Entry(path: "OEBPS/nav.xhtml", data: Data(nav.utf8)),
            ZipArchive.Entry(path: "OEBPS/toc.ncx", data: Data(ncx.utf8)),
        ]
        for (index, file) in files.enumerated() {
            let xhtml = page(title: chapters[index].title, body: chapters[index].body)
            entries.append(ZipArchive.Entry(path: "OEBPS/\(file)", data: Data(xhtml.utf8)))
        }
        for image in images {
            entries.append(ZipArchive.Entry(path: "OEBPS/\(image.path)", data: image.data, stored: true))
        }
        return ZipArchive.archive(entries)
    }

    static func page(title: String, body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><meta charset="UTF-8"/><title>\(escape(title))</title></head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    // MARK: Helpers

    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The first capture group of every match.
    static func matches(_ pattern: String, in s: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
        let ns = s as NSString
        return regex.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    static func decode(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }
}
