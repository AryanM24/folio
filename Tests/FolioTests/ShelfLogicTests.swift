import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import Testing

@testable import Folio

@Suite("Shelf clipboard and captures")
struct ShelfLogicTests {
    @Test func detectsImages() {
        #expect(ClipboardKind.detect(types: ["public.tiff", "public.png"]) == .image)
        #expect(ClipboardKind.detect(types: ["public.heic"]) == .image)
        #expect(ClipboardKind.detect(types: ["public.jpeg", "public.utf8-plain-text"], textLength: 50) == .image)
    }

    @Test func detectsCopiedFiles() {
        // Finder adds an icon image next to the file URL; the files win.
        #expect(ClipboardKind.detect(types: ["public.file-url", "public.tiff"], fileExtensions: ["png", "JPG"]) == .files(images: true))
        #expect(ClipboardKind.detect(types: ["public.file-url"], fileExtensions: ["png", "pdf"]) == .files(images: false))
        #expect(ClipboardKind.detect(types: ["public.file-url"]) == nil)
    }

    @Test func detectsPDFAndText() {
        #expect(ClipboardKind.detect(types: ["com.adobe.pdf"]) == .pdf)
        #expect(ClipboardKind.detect(types: ["public.utf8-plain-text"], textLength: 20) == .text)
        #expect(ClipboardKind.detect(types: ["net.daringfireball.markdown"], textLength: 200) == .text)
        #expect(ClipboardKind.detect(types: ["public.utf8-plain-text"], textLength: 19) == nil)
        #expect(ClipboardKind.detect(types: ["public.html"], textLength: 200) == nil)
        #expect(ClipboardKind.detect(types: []) == nil)
    }

    @Test func ignoresConcealedAndTransientCopies() {
        #expect(ClipboardKind.detect(types: ["org.nspasteboard.ConcealedType", "public.utf8-plain-text"], textLength: 99) == nil)
        #expect(ClipboardKind.detect(types: ["org.nspasteboard.TransientType", "public.png"]) == nil)
    }

    @Test func namesPDFsAfterTheFirstLine() {
        #expect(ClipboardKind.pdfName(forText: "# Meeting notes\n\nBody") == "Meeting notes")
        #expect(ClipboardKind.pdfName(forText: "a/b: c") == "ab c")
        #expect(ClipboardKind.pdfName(forText: "###\nbody") == "Clipboard text")
        #expect(ClipboardKind.pdfName(forText: String(repeating: "x", count: 100)).count == 40)
    }

    @Test func classifiesCaptureFiles() {
        #expect(CaptureRules.kind(of: URL(fileURLWithPath: "/tmp/Screenshot.png")) == .screenshot)
        #expect(CaptureRules.kind(of: URL(fileURLWithPath: "/tmp/Screen Recording.mov")) == .recording)
        #expect(CaptureRules.kind(of: URL(fileURLWithPath: "/tmp/notes.txt")) == nil)
        #expect(CaptureRules.looksLikeRecording("Screen Recording 2026-01-01.mov"))
        #expect(CaptureRules.looksLikeRecording("my vorssaint clip.mp4"))
        #expect(!CaptureRules.looksLikeRecording("holiday.mov"))
    }

    @Test func tagsVorssaintByNameOnly() {
        #expect(CaptureRules.isVorssaint(URL(fileURLWithPath: "/Users/a/Desktop/Vorssaint 12.mov")))
        #expect(CaptureRules.isVorssaint(URL(fileURLWithPath: "/Users/a/Movies/vorssaint/clip.mov")))
        #expect(!CaptureRules.isVorssaint(URL(fileURLWithPath: "/Users/a/Movies/Other/clip.mov")))
        #expect(!CaptureRules.isVorssaint(URL(fileURLWithPath: "/Users/a/Movies/NotVorssaintFolder/clip.mov")))
    }

    @Test func tagsCleanShotAndShottrByDefaultNames() {
        #expect(CaptureRules.app(of: URL(fileURLWithPath: "/Users/a/Desktop/CleanShot 2026-01-31 at 10.00.00@2x.png")) == .cleanShot)
        #expect(CaptureRules.app(of: URL(fileURLWithPath: "/Users/a/Desktop/SCR-20260131-abcd.png")) == .shottr)
        #expect(CaptureRules.app(of: URL(fileURLWithPath: "/Users/a/Movies/Vorssaint/clip.mov")) == .vorssaint)
        #expect(CaptureRules.app(of: URL(fileURLWithPath: "/Users/a/Desktop/SCR-notes.png")) == nil)
        #expect(CaptureRules.app(of: URL(fileURLWithPath: "/Users/a/Desktop/CleanShot notes.png")) == nil)
        #expect(CaptureRules.app(of: URL(fileURLWithPath: "/Users/a/Desktop/Screenshot.png")) == nil)
    }

    @Test func labelsAges() {
        let now = Date()
        #expect(CaptureRules.age(from: now.addingTimeInterval(-10), to: now) == "just now")
        #expect(CaptureRules.age(from: now.addingTimeInterval(-12 * 60), to: now) == "12 min ago")
        #expect(CaptureRules.age(from: now.addingTimeInterval(-3 * 3600 - 5), to: now) == "3 h ago")
    }

    @Test func picksTheFourNewestRecentCaptures() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ShelfPick-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var urls: [URL] = []
        for index in 0..<6 {
            let url = folder.appending(path: "Screenshot \(index).png")
            try Data([0]).write(to: url)
            try FileManager.default.setAttributes(
                [.creationDate: Date().addingTimeInterval(-Double(index) * 60 - 60)], ofItemAtPath: url.path)
            urls.append(url)
        }
        let old = folder.appending(path: "Screenshot old.png")
        try Data([0]).write(to: old)
        try FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(-90_000)], ofItemAtPath: old.path)
        let text = folder.appending(path: "notes.txt")
        try Data([0]).write(to: text)
        let picked = ShelfPanel.pick(urls + [old, text])
        #expect(picked.map(\.url.lastPathComponent) == ["Screenshot 0.png", "Screenshot 1.png", "Screenshot 2.png", "Screenshot 3.png"])
    }
}
