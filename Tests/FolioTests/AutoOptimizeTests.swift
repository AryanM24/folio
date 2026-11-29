import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioConvert
import Testing

@testable import Folio

@Suite("Auto-optimize")
struct AutoOptimizeTests {
    @Test func offByDefault() throws {
        let defaults = try #require(UserDefaults(suiteName: "folio-tests-\(UUID().uuidString)"))
        let optimizer = AutoOptimizer(defaults: defaults)
        #expect(!optimizer.clipboardEnabled && !optimizer.screenshotsEnabled && !optimizer.hotkeyEnabled)
    }

    @Test func picksCopiedImagesOnly() {
        #expect(ClipboardImage.pick(types: ["public.png", "public.tiff"])?.ext == "png")
        #expect(ClipboardImage.pick(types: ["public.jpeg"])?.target == nil)
        #expect(ClipboardImage.pick(types: ["public.tiff"])?.target == .png)
        // Copied files carry an icon image; passwords and transient data are never touched.
        #expect(ClipboardImage.pick(types: ["public.file-url", "public.tiff"]) == nil)
        #expect(ClipboardImage.pick(types: ["org.nspasteboard.ConcealedType", "public.png"]) == nil)
        #expect(ClipboardImage.pick(types: ["public.utf8-plain-text"]) == nil)
        #expect(ClipboardImage.pasteboardType(forExtension: "JPG") == "public.jpeg")
        #expect(ClipboardImage.pasteboardType(forExtension: "heic") == nil)
    }

    /// What an app puts on the clipboard (TIFF) comes back as a smaller PNG.
    @Test func compressesACopiedTIFFToPNG() async throws {
        let image = NSImage(size: NSSize(width: 200, height: 120), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        let tiff = try #require(image.tiffRepresentation)
        let (png, type) = try #require(await AutoOptimizer.compress(tiff, ext: "tiff", target: .png))
        #expect(type == "public.png")
        #expect(png.count < tiff.count)
        #expect(NSImage(data: png)?.size.width == 200)
    }

    @Test func recognisesScreenshots() {
        #expect(ScreenshotFile.isScreenshotName("Screenshot 2026-11-28 at 10.04.12.png"))
        #expect(!ScreenshotFile.isScreenshotName("Holiday.png"))
        #expect(!ScreenshotFile.isCandidate(URL(fileURLWithPath: "/tmp/Screenshot 1.pdf")))
        #expect(!ScreenshotFile.isCandidate(URL(fileURLWithPath: "/tmp/.Screenshot 1.png")))
    }

    /// The swap keeps the name, sends the original to the Trash, and Undo reverses both.
    @Test func swapKeepsTheOriginalInTheTrash() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-shots-\(UUID().uuidString)")
        let trash = folder.appending(path: "Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shot = folder.appending(path: "Screenshot.png")
        let smaller = folder.appending(path: "small.png")
        try Data("original".utf8).write(to: shot)
        try Data("small".utf8).write(to: smaller)
        let fakeTrash: @Sendable (URL) async throws -> URL = { url in
            let target = trash.appending(path: UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }

        let original = try await ScreenshotFile.swap(shot, with: smaller, trash: fakeTrash)
        #expect(try Data(contentsOf: shot) == Data("small".utf8))
        #expect(try Data(contentsOf: original) == Data("original".utf8))

        try await ScreenshotFile.restore(original, to: shot, trash: fakeTrash)
        #expect(try Data(contentsOf: shot) == Data("original".utf8))
        // Nothing was deleted: the optimized copy is in the (fake) Trash.
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 1)
    }
}
