import FolioDocs
import Foundation
import ImageIO
import PDFKit

/// Pages, Keynote and Numbers. Their content is Apple's private IWA format, so Folio reads only
/// the previews the apps embed: `preview.jpg` (the first page or slide) as a JPEG, and
/// `QuickLook/Preview.pdf` (the whole document, when the app saved one) as a PDF. Without the
/// preview a target needs, the pair fails with UNSUPPORTED_PAIR: only the app can render it.
/// Both the single-file (zip) and the older package (folder) forms are read.
nonisolated enum IWorkConverter: FamilyConverter {
    static let family: Format.Family = .document

    static let jpegEntries = ["preview.jpg", "QuickLook/Thumbnail.jpg"]
    static let pdfEntry = "QuickLook/Preview.pdf"

    static func targets(from source: Format) -> [Target] {
        guard [.pages, .key, .numbers].contains(source) else { return [] }
        return [
            Target(
                to: .pdf, fidelity: .visuallyLossless, losslessAvailable: false,
                notes: "The PDF preview the app saved inside the file, when there is one."),
            Target(
                to: .jpeg, fidelity: .lossy, losslessAvailable: false, drops: ["every page or slide after the first"],
                notes: "The preview image the app saved inside the file."),
        ]
    }

    static func convert(_ job: Job) async throws -> Outcome {
        try await offPool {
            let data = try preview(for: job.target, in: job.input, source: job.source)
            try data.write(to: job.output)
            let details: [String: JSONValue] = job.target == .pdf ? ["pages": .int(Int64(PDFDocument(data: data)?.pageCount ?? 0))] : [:]
            let pair = targets(from: job.source).first { $0.to == job.target }
            return Outcome(
                fidelity: pair?.fidelity ?? .lossy, method: "embedded_preview", details: details, dropped: pair?.drops ?? [])
        }
    }

    static func inspect(_ url: URL, format: Format) async throws -> [String: JSONValue] {
        try await offPool {
            let container = try Container(url)
            return [
                "has_pdf_preview": .bool(container.entry(pdfEntry) != nil),
                "has_image_preview": .bool(jpegEntries.contains { container.entry($0) != nil }),
            ]
        }
    }

    static func extract(_ url: URL, format: Format, as kind: ExtractKind, options: ExtractOptions) async throws -> String {
        try await offPool {
            let pdf = try preview(for: .pdf, in: url, source: format)
            return PDFDocument(data: pdf)?.string ?? ""
        }
    }

    /// The embedded preview for `target`, checked to open, or UNSUPPORTED_PAIR naming the app.
    static func preview(for target: Format, in url: URL, source: Format) throws -> Data {
        let container = try Container(url)
        let app = source.appName
        let data: Data?
        switch target {
        case .pdf:
            data = container.entry(pdfEntry).flatMap { PDFDocument(data: $0) != nil ? $0 : nil }
        case .jpeg:
            data = jpegEntries.lazy.compactMap(container.entry).first {
                CGImageSourceCreateWithData($0 as CFData, nil).map(CGImageSourceGetCount) ?? 0 > 0
            }
        default:
            data = nil
        }
        guard let data else {
            throw ConvertError(
                .unsupportedPair, "This file has no \(target == .pdf ? "PDF" : "image") preview inside, so it needs \(app).",
                hint: "Open it in \(app) and choose File › Export To.")
        }
        return data
    }

    /// The file's entries, from the zip (current iWork) or the package folder (iWork '09 and
    /// packages). Read in memory or by a fixed relative path, so a hostile entry reaches nothing.
    struct Container {
        let folder: URL?
        let zip: Data?

        init(_ url: URL) throws {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                (folder, zip) = (url, nil)
            } else {
                (folder, zip) = (nil, try DocumentFamilyConverter.readInput(url))
            }
        }

        func entry(_ path: String) -> Data? {
            if let folder { return try? Data(contentsOf: folder.appending(path: path), options: .mappedIfSafe) }
            return zip.flatMap { ZipArchive.read(path, from: $0) }
        }
    }
}

private nonisolated extension Format {
    var appName: String {
        switch self {
        case .key: "Keynote"
        case .numbers: "Numbers"
        default: "Pages"
        }
    }
}
