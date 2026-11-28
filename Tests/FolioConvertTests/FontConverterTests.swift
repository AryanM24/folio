import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import CoreText
import Testing

@testable import FolioConvert

@Suite("Font conversions", .timeLimit(.minutes(1)))
struct FontConverterTests {
    static let arial = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")
    static let helvetica = URL(fileURLWithPath: "/System/Library/Fonts/Helvetica.ttc")

    func output(_ r: ConvertResult) throws -> URL { URL(fileURLWithPath: try #require(r.output)) }

    func copy(_ font: URL, into folder: URL) throws -> URL {
        let url = folder.appending(path: font.lastPathComponent)
        try FileManager.default.copyItem(at: font, to: url)
        return url
    }

    @Test("ttf → woff → ttf and ttf → woff2 → ttf load in CoreText with every glyph")
    func roundTrips() async throws {
        let folder = try scratchFolder()
        let ttf = try copy(Self.arial, into: folder)
        let original = try FontConverter.read(ttf, as: .ttf)[0]
        for (label, data) in [
            ("sfnt", FontConverter.sfnt(original)), ("woff", try FontConverter.woff(original)),
            ("woff2", try FontConverter.woff2(original)),
        ] {
            let descriptors = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor] ?? []
            let glyphs = descriptors.first.map { CTFontGetGlyphCount(CTFontCreateWithFontDescriptor($0, 12, nil)) } ?? -1
            #expect(glyphs == original.glyphCount, "\(label) loads with \(glyphs) glyphs, not \(original.glyphCount)")
            let file = folder.appending(path: "probe.\(label)")
            try data.write(to: file)
            let fromURL = (CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor])?.count ?? -1
            #expect(fromURL == 1, "\(label) from URL: \(fromURL)")
        }

        for target in [Format.woff, .woff2] {
            let web = await convert(ttf, to: target, into: folder.appending(path: target.rawValue))
            #expect(web.status == .ok, "\(target): \(String(describing: web.error))")
            #expect(web.verification?.passed == true)
            #expect(web.bytesOut ?? 0 < web.bytesIn)
            let back = await convert(try output(web), to: .ttf, into: folder.appending(path: "\(target.rawValue)-back"))
            #expect(back.status == .ok, "\(String(describing: back.error))")
            #expect(back.verification?.passed == true)
            let face = try FontConverter.read(try output(back), as: .ttf)[0]
            #expect(face.glyphCount == original.glyphCount)
            if target == .woff {
                // WOFF 1 keeps every table byte for byte (head's checksum adjustment aside).
                for (tag, table) in original.tables where tag != "head" { #expect(face.tables[tag] == table, "\(tag)") }
            }
        }
    }

    @Test("A collection becomes a folder with one font per face")
    func collection() async throws {
        let folder = try scratchFolder()
        let ttc = try copy(Self.helvetica, into: folder)
        let faces = try FontConverter.read(ttc, as: .ttc)
        #expect(faces.count > 1)
        let result = await convert(ttc, to: .ttf, into: folder.appending(path: "out"))
        #expect(result.status == .ok, "\(String(describing: result.error))")
        #expect(result.verification?.passed == true)
        let files = try FileManager.default.contentsOfDirectory(atPath: try output(result).path)
        #expect(files.count == faces.count)
        #expect(files.contains { $0.hasPrefix("Helvetica") })
    }

    @Test("Inspect names the family and outlines")
    func inspect() async {
        let info = await Engine.inspect(Self.arial)
        #expect(info.meta["family"] == .string("Arial"))
        #expect(info.meta["outlines"] == .string("TrueType"))
        #expect(info.targets.map(\.to) == [.woff, .woff2])
    }

    @Test("Damaged fonts fail cleanly")
    func damaged() async throws {
        let folder = try scratchFolder()
        let bad = folder.appending(path: "bad.woff")
        var data = Data("wOFF".utf8)
        data.append(Data(repeating: 0xFF, count: 60))
        try data.write(to: bad)
        #expect(await convert(bad, to: .ttf, into: folder).error?.code == .corruptInput)
    }

    @Test("Fonts with no tables, or only empty ones, fail instead of crashing the writers")
    func emptyTables() async throws {
        let folder = try scratchFolder()
        let none = folder.appending(path: "none.ttf")
        try Data([0, 1, 0, 0] + [UInt8](repeating: 0, count: 8)).write(to: none)
        for target in [Format.woff, .woff2] {
            #expect(await convert(none, to: target, into: folder).error?.code == .corruptInput, "\(target)")
        }
        // One zero-length table: the WOFF2 Brotli stream would be empty.
        let face = FontConverter.Face(flavor: 0x0001_0000, tables: ["name": Data()])
        #expect(throws: ConvertError.self) { try FontConverter.woff2(face) }
    }
}
