import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioConvert
import FolioKit
import Testing
import UniformTypeIdentifiers

@testable import FolioPreview

@Suite("Font window", .timeLimit(.minutes(1)))
struct FontFileTests {
    @Test("Opens ttf, otf, ttc, woff and woff2")
    func opensFontTypes() {
        #expect(FontDocument.readableContentTypes == FileKind.font.readableTypes)
        for ext in ["ttf", "otf", "ttc"] { #expect(FileKind.kind(for: UTType(filenameExtension: ext)!) == .font, "\(ext)") }
    }

    @Test("Lists every face: one in a ttf, several in a ttc, none in something else")
    func faces() {
        let geneva = FontFile.faces(URL(fileURLWithPath: "/System/Library/Fonts/Geneva.ttf"))
        #expect(geneva.map(\.name) == ["Geneva"])
        #expect(FontFile.faces(URL(fileURLWithPath: "/System/Library/Fonts/Helvetica.ttc")).count > 1)
        #expect(FontFile.faces(URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist")).isEmpty)
    }

    @Test("A woff2 made by Convert reads back with its face")
    func woff2() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-font-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let report = await Engine.run(
            ConvertRequest(inputs: [URL(fileURLWithPath: "/System/Library/Fonts/Geneva.ttf")], target: .woff2, outputDirectory: folder))
        let output = try #require(report.results.first?.output)
        #expect(FontFile.faces(URL(fileURLWithPath: output)).map(\.name) == ["Geneva"])
    }
}
