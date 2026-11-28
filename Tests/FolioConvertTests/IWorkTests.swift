import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioDocs
import PDFKit
import Testing

@testable import FolioConvert

/// iWork files convert from the previews the apps embed, and say they need the app otherwise.
@Suite struct IWorkTests {
    static var jpeg: Data {
        let image = NSImage(size: NSSize(width: 8, height: 6), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return rep.representation(using: .jpeg, properties: [:])!
    }

    static var pdf: Data {
        let document = PDFDocument()
        document.insert(PDFPage(image: NSImage(data: jpeg)!)!, at: 0)
        return document.dataRepresentation()!
    }

    @Test("Formats and aliases")
    func formats() {
        #expect(Format(id: "keynote") == .key && Format(id: "numbers") == .numbers && Format(id: "pages") == .pages)
        #expect(Format.key.family == .document && Format.pages.title == "Pages document")
        #expect(Engine.targets(from: .numbers).map(\.to) == [.pdf, .jpeg])
    }

    @Test("Keynote zip → jpg and pdf from its previews")
    func fromPreviews() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "deck.key")
        try ZipArchive.archive([
            ZipArchive.Entry(path: "Index/Document.iwa", data: Data("x".utf8)),
            ZipArchive.Entry(path: "preview.jpg", data: Self.jpeg),
            ZipArchive.Entry(path: "QuickLook/Preview.pdf", data: Self.pdf),
        ]).write(to: input)
        let jpg = await convert(input, to: .jpeg, verify: false, into: folder)
        #expect(jpg.status == .ok, "\(String(describing: jpg.error))")
        #expect(try Data(contentsOf: URL(fileURLWithPath: try #require(jpg.output))) == Self.jpeg)
        let pdf = await convert(input, to: .pdf, verify: false, into: folder)
        #expect(pdf.status == .ok, "\(String(describing: pdf.error))")
        #expect(PDFDocument(url: URL(fileURLWithPath: try #require(pdf.output)))?.pageCount == 1)
    }

    @Test("A Pages package with no PDF preview fails with UNSUPPORTED_PAIR naming Pages")
    func needsTheApp() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "letter.pages")
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        try Self.jpeg.write(to: input.appending(path: "preview.jpg"))
        let pdf = await convert(input, to: .pdf, verify: false, into: folder)
        #expect(pdf.error?.code == .unsupportedPair)
        #expect(pdf.error?.message.contains("needs Pages") == true)
        let jpg = await convert(input, to: .jpeg, verify: false, into: folder)
        #expect(jpg.status == .ok, "\(String(describing: jpg.error))")
    }
}
