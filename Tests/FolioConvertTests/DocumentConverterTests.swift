import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioDocs
import Testing

@testable import FolioConvert

/// A fresh folder per test, so parallel tests never see each other's outputs.
func scratchFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "folio-convert-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Runs one conversion through the engine and returns its only result.
func convert(_ input: URL, to target: Format, quality: Quality = .balanced, verify: Bool = true, into folder: URL) async -> ConvertResult {
    let request = ConvertRequest(inputs: [input], target: target, quality: quality, outputDirectory: folder, verify: verify)
    return await Engine.run(request).results[0]
}

/// A small formatted Word document: heading, bold run, list-free body text.
func writeDocx(to url: URL, paragraphs: Int = 3) throws {
    let doc = NSMutableAttributedString()
    doc.append(NSAttributedString(string: "Quarterly report\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 18)]))
    for i in 1...paragraphs {
        doc.append(
            NSAttributedString(
                string: "Paragraph \(i): the quick brown fox jumps over the lazy dog, with numbers 12345.\n",
                attributes: [.font: NSFont(name: "Helvetica", size: 12) ?? NSFont.systemFont(ofSize: 12)]))
    }
    let data = try doc.data(
        from: NSRange(location: 0, length: doc.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
    try data.write(to: url)
}

/// A loopback TCP listener that records whether anything connected to it.
final class Listener {
    let fd: Int32
    let port: UInt16

    init() {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        self.fd = fd
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) } }
        listen(fd, 16)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        port = UInt16(bigEndian: addr.sin_port)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    /// Connections waiting in the backlog (each one a fetch attempt).
    func connections() -> Int {
        var n = 0
        while case let client = accept(fd, nil, nil), client >= 0 {
            close(client)
            n += 1
        }
        return n
    }

    deinit { close(fd) }
}

@Suite("Document conversions", .timeLimit(.minutes(1)))
struct DocumentConverterTests {
    @Test("Lossless is offered only between text and Markdown")
    func losslessPairs() {
        for source in DocumentFamilyConverter.sources {
            for target in DocumentFamilyConverter.targets(from: source) where target.losslessAvailable {
                #expect([(Format.txt, Format.md), (.md, .txt)].contains { $0 == (source, target.to) })
            }
        }
        #expect(!DocumentFamilyConverter.targets(from: .md).contains { $0.to == .md })
        let docxToRTF = DocumentFamilyConverter.target(from: .docx, to: .rtf)
        #expect(docxToRTF.fidelity == .visuallyLossless)
        #expect(docxToRTF.drops.contains("tracked changes"))
        #expect(DocumentFamilyConverter.target(from: .docx, to: .md).fidelity == .contentOnly)
    }

    @Test("docx → PDF from a background task, verified")
    func docxToPDFInBackground() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "report.docx")
        try writeDocx(to: input, paragraphs: 40)
        let result = await Task.detached { await convert(input, to: .pdf, into: folder) }.value
        #expect(result.status == .ok, "\(String(describing: result.error))")
        #expect(result.fidelity == .visuallyLossless)
        #expect(result.verification?.passed == true)
        #expect((result.details["pages"]).map { $0 != .int(0) } == true)
        let pdf = try Data(contentsOf: URL(fileURLWithPath: try #require(result.output)))
        #expect(pdf.starts(with: Array("%PDF".utf8)))
    }

    @Test("docx → Markdown → text, each step verified")
    func docxToMarkdownToText() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "notes.docx")
        try writeDocx(to: input)
        let md = await convert(input, to: .md, into: folder)
        #expect(md.status == .ok, "\(String(describing: md.error))")
        #expect(md.fidelity == .contentOnly)
        #expect(md.dropped.contains("page layout"))
        #expect(md.verification?.passed == true)
        let mdURL = URL(fileURLWithPath: try #require(md.output))
        #expect(try String(contentsOf: mdURL, encoding: .utf8).contains("quick brown fox"))

        let txt = await convert(mdURL, to: .txt, into: folder)
        #expect(txt.status == .ok)
        #expect(txt.verification?.passed == true)
        let text = try String(contentsOf: URL(fileURLWithPath: try #require(txt.output)), encoding: .utf8)
        #expect(text.contains("Paragraph 3: the quick brown fox"))
        #expect(!text.contains("**"))
    }

    @Test("Text ↔ Markdown lossless is a verified copy")
    func textMarkdownLossless() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "plain.txt")
        try Data("A *literal* line\n".utf8).write(to: input)
        let result = await convert(input, to: .md, quality: .lossless, into: folder)
        #expect(result.status == .ok)
        #expect(result.fidelity == .lossless)
        #expect(result.verification?.checks.contains("bytes identical") == true)
        // Lossless docx → rtf isn't possible, and the engine says so rather than degrading.
        let docx = folder.appending(path: "a.docx")
        try writeDocx(to: docx)
        #expect(await convert(docx, to: .rtf, quality: .lossless, into: folder).error?.code == .losslessUnavailable)
    }

    @Test("Markdown → HTML carries no network references")
    func markdownToHTML() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "readme.md")
        try Data("# Hello\n\nSome **bold** text.\n\n![logo](https://example.com/logo.png)\n".utf8).write(to: input)
        let result = await convert(input, to: .html, into: folder)
        #expect(result.status == .ok, "\(String(describing: result.error))")
        #expect(result.verification?.passed == true)
        let html = try String(contentsOf: URL(fileURLWithPath: try #require(result.output)), encoding: .utf8)
        #expect(html.contains("<strong>bold</strong>"))
        // The page forbids remote loads, and Folio adds no scripts, stylesheets or fonts of its own.
        #expect(html.contains("default-src 'none'"))
        #expect(!html.contains("<script"))
        #expect(!html.contains("<link"))
    }

    @Test("Remote resources are stripped before HTML is imported")
    func remoteResourcesStripped() {
        let html = """
            <img src="https://tracker.example/p.gif"><img src='//cdn.example/x.png' alt="x">
            <link rel="stylesheet" href="http://example.com/a.css"><script src=https://e.com/a.js></script>
            <img srcset="a.png 1x, https://e.com/b.png 2x"><iframe src="https://e.com"></iframe>
            <style>@import url(https://e.com/f.css); body { background: url('http://e.com/bg.png') }</style>
            <a href="https://example.com">a link</a><img src="local.png">
            """
        let safe = HTMLLockdown.withoutRemoteResources(html)
        #expect(!safe.contains("tracker.example"))
        #expect(!safe.contains("cdn.example"))
        #expect(!safe.contains("e.com/"))
        #expect(!safe.contains("http://example.com/a.css"))
        #expect(safe.contains("<a href=\"https://example.com\">"))  // links aren't fetched
        #expect(safe.contains("src=\"local.png\""))
    }

    @Test(
        "Encoded and obfuscated resource URLs are blanked too",
        arguments: [
            #"<img src="&#104;ttps://evil.example/x.png">"#,
            #"<img src="ht&#x09;tp://evil.example/x.png">"#,
            #"<img src="https&colon;//evil.example/x.png">"#,
            #"<img src="  //evil.example/x.png">"#,
            #"<img src="javascript:fetch('//evil.example')">"#,
            #"<img srcset="a.png 1x, https://evil.example/x.png 2x">"#,
            #"<p style="background: u\72l(https://evil.example/x.png)">x</p>"#,
            #"<style>@import 'https://evil.example/a.css';</style>"#,
            #"<style>p { background: url(&quot;https://evil.example/x.png&quot;) }</style>"#,
            #"<style>p { background: image-set("https://evil.example/x.png" 1x) }</style>"#,
            #"<p style=background:url(https://evil.example/x.png)>x</p>"#,
        ])
    func obfuscatedURLs(html: String) {
        #expect(!HTMLLockdown.withoutRemoteResources(html).contains("evil.example"))
    }

    @Test(
        "CSS can't break out of its style block or attribute",
        arguments: [
            #"<style>p{} \3c /style\3e \3c img src=http://evil.example/x.png\3e </style>"#,
            #"<style>p{} &lt;/style&gt;&lt;img src=http://evil.example/x.png&gt;</style>"#,
            #"<p style="color:red\3e \3c img src=http://evil.example/x.png\3e ">x</p>"#,
        ])
    func cssBreakouts(html: String) {
        let safe = HTMLLockdown.lockedDown(html)
        #expect(!safe.contains("<img") && !safe.contains("evil.example"))
        #expect(!HTMLLockdown.safeCSS(#"\3c /style\3e &lt;b&gt;</style>"#).contains("<"))
    }

    @Test("Relative, fragment and data URLs survive")
    func safeURLsKept() {
        let html = #"<img src="images/a.png"><img src="data:image/png;base64,AAAA"><style>p { background: url(bg.png) }</style>"#
        let safe = HTMLLockdown.withoutRemoteResources(html)
        #expect(safe.contains("images/a.png"))
        #expect(safe.contains("data:image/png;base64,AAAA"))
        #expect(safe.contains("url(bg.png)"))
    }

    @Test("Converting HTML or Markdown never fetches a remote image")
    func noFetch() async throws {
        let listener = Listener()
        let folder = try scratchFolder()
        let url = "http://127.0.0.1:\(listener.port)/pixel.png"
        let html = folder.appending(path: "page.html")
        try Data("<html><body><p>Hello there</p><img src=\"\(url)\"><link rel=stylesheet href=\"\(url)\"></body></html>".utf8)
            .write(to: html)
        let md = folder.appending(path: "page.md")
        try Data("Hello there\n\n![pixel](\(url))\n".utf8).write(to: md)

        let fromHTML = await convert(html, to: .docx, into: folder)
        #expect(fromHTML.status == .ok, "\(String(describing: fromHTML.error))")
        let fromMarkdown = await convert(md, to: .pdf, into: folder)
        #expect(fromMarkdown.status == .ok, "\(String(describing: fromMarkdown.error))")
        // The 0.3 readers: EPUB chapters and mail bodies go through the same lockdown.
        let epub = folder.appending(path: "book.epub")
        try handmadeEPUB(chapters: [
            #"<p>Hello there</p><img src="\#(url)"/><link rel="stylesheet" href="\#(url)"/>"#,
            #"<p style="background:url(\#(url))">Two</p>"#,
        ]).write(to: epub)
        let fromEPUB = await convert(epub, to: .pdf, into: folder)
        #expect(fromEPUB.status == .ok, "\(String(describing: fromEPUB.error))")
        let eml = folder.appending(path: "note.eml")
        try sampleEML(remote: url).write(to: eml)
        let fromMail = await convert(eml, to: .docx, into: folder)
        #expect(fromMail.status == .ok, "\(String(describing: fromMail.error))")
        try await Task.sleep(for: .milliseconds(200))
        #expect(listener.connections() == 0)
    }

    @Test("RTFD and web archives convert both ways, verified")
    func rtfdAndWebArchive() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "memo.docx")
        try writeDocx(to: input)
        let rtfd = await convert(input, to: .rtfd, into: folder)
        #expect(rtfd.status == .ok, "\(String(describing: rtfd.error))")
        #expect(rtfd.verification?.passed == true)
        let package = URL(fileURLWithPath: try #require(rtfd.output))
        #expect(FileManager.default.fileExists(atPath: package.appending(path: "TXT.rtf").path))
        let back = await convert(package, to: .txt, into: folder)
        #expect(back.status == .ok, "\(String(describing: back.error))")
        #expect(try String(contentsOf: URL(fileURLWithPath: try #require(back.output)), encoding: .utf8).contains("quick brown fox"))

        let archive = await convert(input, to: .webarchive, into: folder)
        #expect(archive.status == .ok, "\(String(describing: archive.error))")
        #expect(archive.verification?.passed == true)
        let md = await convert(URL(fileURLWithPath: try #require(archive.output)), to: .md, into: folder)
        #expect(md.status == .ok, "\(String(describing: md.error))")
        #expect(md.verification?.passed == true)
    }

    @Test("pptx → Markdown: slide order from presentation.xml, titles, body and notes")
    func pptxToMarkdown() async throws {
        func slide(_ title: String, _ body: String) -> Data {
            Data(
                (#"<p:sld xmlns:a="a" xmlns:p="p"><p:cSld><p:spTree>"#
                    + #"<p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>\#(title)</a:t></a:r></a:p></p:txBody></p:sp>"#
                    + #"<p:sp><p:nvSpPr><p:nvPr><p:ph idx="1"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>\#(body)</a:t></a:r><a:r><a:t> more</a:t></a:r></a:p></p:txBody></p:sp>"#
                    + #"<p:sp><p:nvSpPr><p:nvPr><p:ph type="sldNum"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>7</a:t></a:r></a:p></p:txBody></p:sp>"#
                    + "</p:spTree></p:cSld></p:sld>").utf8)
        }
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
        let entries = [
            ZipArchive.Entry(
                path: "ppt/presentation.xml",
                data: Data(
                    #"<p:presentation xmlns:p="p" xmlns:r="r"><p:sldIdLst><p:sldId id="256" r:id="rId9"/><p:sldId id="257" r:id="rId2"/></p:sldIdLst></p:presentation>"#
                        .utf8)),
            ZipArchive.Entry(
                path: "ppt/_rels/presentation.xml.rels",
                data: Data(
                    (#"<Relationships><Relationship Id="rId2" Type="\#(rel)slide" Target="slides/slide1.xml"/>"#
                        + #"<Relationship Target="slides/slide2.xml" Id="rId9" Type="\#(rel)slide"/></Relationships>"#).utf8)),
            ZipArchive.Entry(path: "ppt/slides/slide1.xml", data: slide("Second", "Beta")),
            ZipArchive.Entry(path: "ppt/slides/slide2.xml", data: slide("First", "Alpha")),
            ZipArchive.Entry(
                path: "ppt/slides/_rels/slide2.xml.rels",
                data: Data(
                    #"<Relationships><Relationship Id="rId1" Type="\#(rel)notesSlide" Target="../notesSlides/notesSlide1.xml"/></Relationships>"#
                        .utf8)),
            ZipArchive.Entry(
                path: "ppt/notesSlides/notesSlide1.xml",
                data: Data(
                    #"<p:notes xmlns:a="a" xmlns:p="p"><p:cSld><p:spTree><p:sp><p:nvSpPr><p:nvPr><p:ph type="sldImg"/></p:nvPr></p:nvSpPr></p:sp><p:sp><p:nvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>Say hello</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:notes>"#
                        .utf8)),
        ]
        let folder = try scratchFolder()
        let input = folder.appending(path: "deck.pptx")
        try ZipArchive.archive(entries).write(to: input)
        let md = await convert(input, to: .md, into: folder)
        #expect(md.status == .ok, "\(String(describing: md.error))")
        #expect(md.details["slides"] == .int(2))
        let text = try String(contentsOf: URL(fileURLWithPath: try #require(md.output)), encoding: .utf8)
        #expect(text == "## First\n\nAlpha more\n\nNotes: Say hello\n\n## Second\n\nBeta more\n")
        let txt = await convert(input, to: .txt, into: folder)
        #expect(try String(contentsOf: URL(fileURLWithPath: try #require(txt.output)), encoding: .utf8).hasPrefix("First\n\nAlpha more"))
        #expect(await convert(input, to: .pdf, into: folder).error?.code == .unsupportedPair)
    }

    @Test("Inspect and extract a Word document")
    func inspectAndExtract() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "info.docx")
        try writeDocx(to: input)
        let info = await Engine.inspect(input)
        #expect(info.error == nil)
        #expect(info.meta["has_tables"] == .bool(false))
        if case .int(let words) = info.meta["words"] { #expect(words > 30) } else { Issue.record("no word count") }
        #expect(info.targets.contains { $0.to == .pdf })
        let markdown = try await Engine.extract(input, as: .markdown)
        #expect(markdown.contains("quick brown fox"))
        let text = try await Engine.extract(input, as: .text)
        #expect(text.contains("Quarterly report"))
    }
}
