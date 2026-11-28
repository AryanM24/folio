import FolioDocs
import Foundation

/// PowerPoint (pptx): slide text and speaker notes, in slide order, as Markdown or text.
///
/// The order comes from `ppt/presentation.xml` and its relationships; each slide gives its
/// title placeholder (as `##`) and the paragraphs of every other shape; the notes slide gives
/// the notes body. Layout, images and charts are left out. The package is read in memory, so
/// a hostile entry name can reach nothing on disk.
nonisolated enum SlidesConverter: FamilyConverter {
    static let family: Format.Family = .document

    struct Slide: Sendable {
        var title: String?
        var paragraphs: [String]
        var notes: [String]
    }

    static func targets(from source: Format) -> [Target] {
        guard source == .pptx else { return [] }
        return [Format.md, .txt].map {
            Target(to: $0, fidelity: .contentOnly, losslessAvailable: false, drops: ["layout", "images", "charts", "animations"])
        }
    }

    static func convert(_ job: Job) async throws -> Outcome {
        try await offPool {
            let slides = try deck(DocumentFamilyConverter.readInput(job.input))
            let text = render(slides, markdown: job.target == .md)
            try Data(text.utf8).write(to: job.output)
            let verification =
                job.verify
                ? DocumentFamilyConverter.compare(text, DocumentFamilyConverter.decode(try Data(contentsOf: job.output))) : nil
            return Outcome(
                fidelity: .contentOnly, method: "extract", details: ["slides": .int(Int64(slides.count))],
                dropped: ["layout", "images", "charts", "animations"], verification: verification)
        }
    }

    static func inspect(_ url: URL, format: Format) async throws -> [String: JSONValue] {
        try await offPool {
            let slides = try deck(DocumentFamilyConverter.readInput(url))
            var meta: [String: JSONValue] = [
                "slides": .int(Int64(slides.count)), "has_notes": .bool(slides.contains { !$0.notes.isEmpty }),
            ]
            if let title = slides.first?.title { meta["title"] = .string(title) }
            return meta
        }
    }

    static func extract(_ url: URL, format: Format, as kind: ExtractKind, options: ExtractOptions) async throws -> String {
        try await offPool { render(try deck(DocumentFamilyConverter.readInput(url)), markdown: kind == .markdown) }
    }

    static func render(_ slides: [Slide], markdown: Bool) -> String {
        var blocks: [String] = []
        for (index, slide) in slides.enumerated() {
            let title = slide.title ?? "Slide \(index + 1)"
            blocks.append(markdown ? "## " + title : title)
            blocks += slide.paragraphs
            if !slide.notes.isEmpty { blocks.append("Notes: " + slide.notes.joined(separator: "\n")) }
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    // MARK: Reading

    static func deck(_ zip: Data) throws -> [Slide] {
        guard let presentation = ZipArchive.read("ppt/presentation.xml", from: zip) else {
            throw ConvertError(.corruptInput, "This isn't a PowerPoint file: ppt/presentation.xml is missing.")
        }
        let rels = relationships(ZipArchive.read("ppt/_rels/presentation.xml.rels", from: zip))
        let ids = attributeValues(#"<p:sldId\b[^>]*?\br:id\s*=\s*"([^"]+)""#, in: presentation)
        return ids.compactMap { id -> Slide? in
            guard let target = rels.first(where: { $0.id == id })?.target,
                let path = ZipArchive.resolve(target, from: "ppt/presentation.xml"),
                let xml = ZipArchive.read(path, from: zip)
            else { return nil }
            let shapes = ShapeParser(xml).shapes
            let title = shapes.first { ["title", "ctrTitle"].contains($0.placeholder) }?.paragraphs.joined(separator: " ")
            let skipped: Set<String> = ["title", "ctrTitle", "sldNum", "dt", "ftr", "hdr"]
            let body = shapes.filter { !skipped.contains($0.placeholder ?? "") }.flatMap(\.paragraphs)
            var notes: [String] = []
            let slideRels = relationships(ZipArchive.read(relsPath(for: path), from: zip))
            if let note = slideRels.first(where: { $0.type.hasSuffix("/notesSlide") }),
                let notesPath = ZipArchive.resolve(note.target, from: path), let notesXML = ZipArchive.read(notesPath, from: zip)
            {
                notes = ShapeParser(notesXML).shapes.filter { $0.placeholder == "body" }.flatMap(\.paragraphs)
            }
            return Slide(title: title.flatMap { $0.isEmpty ? nil : $0 }, paragraphs: body, notes: notes)
        }
    }

    /// `ppt/slides/slide1.xml` → `ppt/slides/_rels/slide1.xml.rels`.
    static func relsPath(for path: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        return folder + "/_rels/" + (path as NSString).lastPathComponent + ".rels"
    }

    struct Relationship {
        var id: String
        var type: String
        var target: String
    }

    static func relationships(_ data: Data?) -> [Relationship] {
        guard let data else { return [] }
        let xml = String(decoding: data, as: UTF8.self)
        let tag = try! NSRegularExpression(pattern: #"<Relationship\b[^>]*>"#)
        let attribute = try! NSRegularExpression(pattern: #"(\w+)\s*=\s*"([^"]*)""#)
        let ns = xml as NSString
        return tag.matches(in: xml, range: NSRange(location: 0, length: ns.length)).map { match in
            let element = ns.substring(with: match.range) as NSString
            var values: [String: String] = [:]
            for a in attribute.matches(in: element as String, range: NSRange(location: 0, length: element.length)) {
                values[element.substring(with: a.range(at: 1))] = element.substring(with: a.range(at: 2))
            }
            return Relationship(id: values["Id"] ?? "", type: values["Type"] ?? "", target: values["Target"] ?? "")
        }
    }

    static func attributeValues(_ pattern: String, in data: Data) -> [String] {
        let xml = String(decoding: data, as: UTF8.self)
        let regex = try! NSRegularExpression(pattern: pattern)
        let ns = xml as NSString
        return regex.matches(in: xml, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    /// Shapes (`p:sp`, `p:graphicFrame`) with their placeholder type and paragraph text.
    final class ShapeParser: NSObject, XMLParserDelegate {
        struct Shape {
            var placeholder: String?
            var paragraphs: [String] = []
        }
        private(set) var shapes: [Shape] = []
        private var current: Shape?
        private var paragraph: String?
        private var inText = false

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
            switch name {
            case "p:sp", "p:graphicFrame": current = Shape()
            case "p:ph": current?.placeholder = attributes["type"] ?? "body"
            case "a:p": paragraph = ""
            case "a:t": inText = true
            case "a:br": paragraph? += "\n"
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inText { paragraph? += string }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            switch name {
            case "a:t": inText = false
            case "a:p":
                if let text = paragraph?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { current?.paragraphs.append(text) }
                paragraph = nil
            case "p:sp", "p:graphicFrame":
                if let current { shapes.append(current) }
                current = nil
            default: break
            }
        }
    }
}
