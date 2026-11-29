import AppKit  // Not Foundation: the Command Line Tools lack its Testing overlay.
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import FolioImage

@Suite("Rotate and app icon tools")
struct NewImageToolTests {
    @Test func rotatingSwapsWidthAndHeightAndKeepsTheFormat() throws {
        let (out, type) = try ImageToolOps.reorient(TestImages.data(.png, width: 400, height: 300), .right)
        #expect(type == .png)
        #expect(TestImages.size(of: out) == CGSize(width: 300, height: 400))
    }

    @Test func flippingKeepsTheSize() throws {
        let (out, _) = try ImageToolOps.reorient(TestImages.data(.jpeg, width: 400, height: 300), .flipHorizontal)
        #expect(TestImages.size(of: out) == CGSize(width: 400, height: 300))
    }

    @Test func iconHasEverySize() throws {
        let icns = try ImageToolOps.icns(TestImages.data(.png, width: 400, height: 300))
        let source = try #require(CGImageSourceCreateWithData(icns as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.icns.identifier)
        let widths = (0..<CGImageSourceGetCount(source)).compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil)?.width }
        #expect(Set(widths).isSuperset(of: [16, 32, 128, 256, 512, 1024]))
    }
}
