import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioDocs
import PDFKit
import Testing

@testable import FolioConvert

/// A small EPUB built by hand, the way other tools lay one out (OPF in a subfolder).
func handmadeEPUB(chapters: [String], extra: [ZipArchive.Entry] = [], manifest: String = "", head: String = "") -> Data {
    let items = chapters.indices.map { #"<item id="c\#($0)" href="text/c\#($0).xhtml" media-type="application/xhtml+xml"/>"# }
    let refs = chapters.indices.map { #"<itemref idref="c\#($0)"/>"# }
    let opf =
        #"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Hand Made</dc:title><dc:creator>A. Writer</dc:creator></metadata><manifest>"#
        + items.joined() + manifest + "</manifest><spine>" + refs.joined() + "</spine></package>"
    let container =
        #"<?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#
    var entries = [
        ZipArchive.Entry(path: "mimetype", data: Data("application/epub+zip".utf8), stored: true),
        ZipArchive.Entry(path: "META-INF/container.xml", data: Data(container.utf8)),
        ZipArchive.Entry(path: "OPS/book.opf", data: Data(opf.utf8)),
    ]
    for (index, body) in chapters.enumerated() {
        let page =
            #"<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>x</title>"# + head + "</head><body>" + body
            + "</body></html>"
        entries.append(ZipArchive.Entry(path: "OPS/text/c\(index).xhtml", data: Data(page.utf8)))
    }
    return ZipArchive.archive(entries + extra)
}

/// A 1×1 PNG.
let pixelPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

@Suite("Ebooks", .timeLimit(.minutes(1)))
struct EbookTests {
    @Test("Markdown → EPUB → text: Folio reads back exactly what it wrote")
    func writeThenRead() async throws {
        let folder = try scratchFolder()
        let md = folder.appending(path: "novel.md")
        try Data("# Chapter One\n\nIt was a *dark* night.\n\n- first\n- second\n\n# Chapter Two\n\nThe end & after.\n".utf8).write(to: md)
        let epub = await convert(md, to: .epub, into: folder)
        #expect(epub.status == .ok, "\(String(describing: epub.error))")
        #expect(epub.verification?.passed == true)
        let data = try Data(contentsOf: URL(fileURLWithPath: try #require(epub.output)))

        // A valid package: mimetype stored first, then the container, nav and one file per chapter.
        let paths = try #require(ZipArchive.paths(in: data))
        #expect(paths.first == "mimetype")
        #expect(data[30..<38] == Data("mimetype".utf8))
        #expect(data[8] == 0)  // compression method: stored
        #expect(paths.contains("META-INF/container.xml") && paths.contains("OEBPS/nav.xhtml") && paths.contains("OEBPS/toc.ncx"))
        #expect(paths.filter { $0.hasPrefix("OEBPS/chapter-") }.count == 2)
        let chapter = String(decoding: try #require(ZipArchive.read("OEBPS/chapter-1.xhtml", from: data)), as: UTF8.self)
        #expect((try? XMLDocument(xmlString: chapter, options: [])) != nil, "chapters must be well-formed XHTML")

        let txt = await convert(URL(fileURLWithPath: try #require(epub.output)), to: .txt, into: folder)
        #expect(txt.status == .ok, "\(String(describing: txt.error))")
        #expect(txt.verification?.passed == true)
        let back = try String(contentsOf: URL(fileURLWithPath: try #require(txt.output)), encoding: .utf8)
        let original = try DocumentFamilyConverter.plainText(of: Data(contentsOf: md), as: .md)
        #expect(DocumentFamilyConverter.normalized(back) == DocumentFamilyConverter.normalized(original))
    }

    @Test("EPUB → PDF keeps the text")
    func epubToPDF() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "book.epub")
        try handmadeEPUB(chapters: ["<h1>Start</h1><p>Alpha beta gamma.</p>", "<p>Delta epsilon.</p>"]).write(to: input)
        let pdf = await convert(input, to: .pdf, into: folder)
        #expect(pdf.status == .ok, "\(String(describing: pdf.error))")
        #expect(pdf.verification?.passed == true)
        let output = URL(fileURLWithPath: try #require(pdf.output))
        let text = try #require(PDFDocument(url: output)?.string)
        let book = try await Engine.extract(input, as: .text)
        #expect(DocumentFamilyConverter.normalized(text) == DocumentFamilyConverter.normalized(book))
        #expect(book.contains("Alpha beta gamma.") && book.contains("Delta epsilon."))
    }

    @Test("Package images are inlined; links out of the package and to the web are not followed")
    func imagesStayInside() throws {
        let body = #"<p>Pic</p><img src="../images/dot.png"/><img src="../../../etc/passwd"/><img src="https://example.com/x.png"/>"#
        let data = handmadeEPUB(
            chapters: [body], extra: [ZipArchive.Entry(path: "OPS/images/dot.png", data: pixelPNG)],
            manifest: #"<item id="img" href="images/dot.png" media-type="image/png"/>"#)
        let book = try EPUB.read(data)
        #expect(book.title == "Hand Made" && book.author == "A. Writer")
        let chapter = try #require(book.chapters.first)
        #expect(chapter.contains("data:image/png;base64," + pixelPNG.base64EncodedString()))
        #expect(chapter.contains("../../../etc/passwd"))  // left as is: it resolves to nothing, and nothing reads the disk
        #expect(ZipArchive.resolve("../../../etc/passwd", from: "OPS/text/c0.xhtml") == nil)
        #expect(!HTMLLockdown.lockedDown(chapter).contains("example.com"))
    }

    @Test("The package's own stylesheets apply, locked down")
    @MainActor func linkedStylesheets() throws {
        let css = ".big { color: #ff0000 } @import url(https://evil.example/x.css); p { background: url(https://example.com/bg.png) }"
        let data = handmadeEPUB(
            chapters: [#"<p class="big">Hello</p>"#],
            extra: [ZipArchive.Entry(path: "OPS/styles/book.css", data: Data(css.utf8))],
            manifest: #"<item id="css" href="styles/book.css" media-type="text/css"/>"#,
            head: #"<link rel="stylesheet" type="text/css" href="../styles/book.css"/>"#
                + #"<link rel="stylesheet" href="https://example.com/remote.css"/>"#)
        let book = try EPUB.read(data)
        let chapter = try #require(book.chapters.first)
        #expect(chapter.contains(".big { color: #ff0000 }"))
        let locked = HTMLLockdown.lockedDown(chapter)
        #expect(!locked.contains("evil.example") && !locked.contains("example.com"))
        let text = try DocumentCodec.book(book, title: "x").text
        let start = (text.string as NSString).range(of: "Hello").location
        let color = (text.attribute(.foregroundColor, at: start, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB)
        #expect((color?.redComponent ?? 0) > 0.9 && (color?.greenComponent ?? 1) < 0.1)
    }

    @Test(
        "A stylesheet can't inject markup",
        arguments: [
            "p{} </style><img src=http://evil.example/x.png>",
            #"p{} \3c /style\3e \3c img src=http://evil.example/x.png\3e "#,
            "p{} &lt;/style&gt;&lt;img src=http://evil.example/x.png&gt;",
        ])
    func stylesheetBreakouts(css: String) throws {
        let data = handmadeEPUB(
            chapters: ["<p>Hi</p>"], extra: [ZipArchive.Entry(path: "OPS/book.css", data: Data(css.utf8))],
            head: #"<link rel="stylesheet" href="../book.css"/>"#)
        let locked = HTMLLockdown.lockedDown(try #require(try EPUB.read(data).chapters.first))
        #expect(!locked.contains("<img") && !locked.contains("evil.example"))
        #expect(locked.components(separatedBy: "</style>").count == 2)  // the one block it was given
    }

    @Test("Inspect an EPUB, and refuse DRM")
    func inspectAndDRM() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "info.epub")
        try handmadeEPUB(chapters: ["<p>One two three.</p>"]).write(to: input)
        let info = await Engine.inspect(input)
        #expect(info.error == nil)
        #expect(info.meta["chapters"] == .int(1))
        #expect(info.meta["title"] == .string("Hand Made"))
        #expect(info.targets.contains { $0.to == .docx })

        let locked = folder.appending(path: "locked.epub")
        try handmadeEPUB(chapters: ["<p>x</p>"], extra: [ZipArchive.Entry(path: "META-INF/rights.xml", data: Data("<rights/>".utf8))])
            .write(to: locked)
        #expect(await convert(locked, to: .txt, into: folder).error?.code == .encrypted)
    }

    @Test("Images are stored in the package and read back")
    func imagesAreEmbedded() throws {
        let text = NSMutableAttributedString(string: "Before ")
        let attachment = NSTextAttachment(fileWrapper: FileWrapper(regularFileWithContents: pixelPNG))
        attachment.fileWrapper?.preferredFilename = "dot.png"
        text.append(NSAttributedString(attachment: attachment))
        text.append(NSAttributedString(string: " after\n"))
        let data = try EPUB.data(from: text, title: "Pictures")
        #expect(ZipArchive.read("OEBPS/images/image-1.png", from: data) == pixelPNG)
        let opf = String(decoding: try #require(ZipArchive.read("OEBPS/content.opf", from: data)), as: UTF8.self)
        #expect(opf.contains(#"href="images/image-1.png" media-type="image/png""#))
        let chapter = String(decoding: try #require(ZipArchive.read("OEBPS/chapter-1.xhtml", from: data)), as: UTF8.self)
        #expect(chapter.contains(#"<img src="images/image-1.png""#) && !chapter.contains("folio-image-"))
        #expect((try? XMLDocument(xmlString: chapter, options: [])) != nil)
        let book = try EPUB.read(data)
        #expect(book.chapters.first?.contains("data:image/png;base64," + pixelPNG.base64EncodedString()) == true)
    }

    @Test("Word → EPUB splits at each Heading 1")
    func chaptersFromHeadings() throws {
        let text = NSMutableAttributedString()
        for (style, line) in [(TextStyle.title, "Book"), (.heading1, "One"), (.body, "a"), (.heading1, "Two"), (.body, "b")] {
            text.append(NSAttributedString(string: line + "\n", attributes: [.font: style.font]))
        }
        let data = try EPUB.data(from: text, title: "Book")
        let paths = try #require(ZipArchive.paths(in: data))
        #expect(paths.filter { $0.hasPrefix("OEBPS/chapter-") }.count == 2)  // the title rides with the first chapter
        let nav = String(decoding: try #require(ZipArchive.read("OEBPS/nav.xhtml", from: data)), as: UTF8.self)
        #expect(nav.contains(">Book</a>") && nav.contains(">Two</a>"))
    }
}
