public import CoreGraphics
import FolioSheets
public import Foundation
import ImageIO
import PDFKit
public import UniformTypeIdentifiers
import Vision

/// Tables, lists and paragraphs from scans and photos, with Vision's `RecognizeDocumentsRequest`
/// (macOS 26). Feeds two things: spreadsheets from scanned tables (the `sheets.fromScan` tool) and
/// Markdown with real tables for `folio_extract` on scanned PDFs.
public nonisolated enum DocumentTables {
    public static var isAvailable: Bool {
        if #available(macOS 26, *) { true } else { false }
    }

    public static let inputTypes: [UTType] = [.pdf, .image]

    /// One page read as Markdown (headings, paragraphs, lists and GitHub tables in reading order),
    /// plus its tables as grids of cell text.
    public struct Page: Sendable, Equatable {
        public var markdown: String
        public var tables: [[[String]]]
    }

    /// Reads one image. Throws `UNAVAILABLE` before macOS 26.
    public static func read(_ image: CGImage) async throws -> Page {
        guard #available(macOS 26, *) else { throw IntelligenceError.needsMacOS26("Reading tables from scans") }
        // `perform` is Vision's async API; it doesn't block a cooperative thread while it works.
        let observations = try await RecognizeDocumentsRequest().perform(on: image)
        return page(from: observations)
    }

    /// Every page or image in `url`, in order: a PDF's pages rendered at 200 dpi, or the image.
    public static func read(_ url: URL, pages: ClosedRange<Int>? = nil) async throws -> [Page] {
        guard isAvailable else { throw IntelligenceError.needsMacOS26("Reading tables from scans") }
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        if type.conforms(to: .pdf) {
            let count = try await offPool { () throws -> Int in
                guard let document = PDFDocument(url: url), !document.isLocked else {
                    throw IntelligenceError(.unsupportedInput, "\(url.lastPathComponent) is locked or isn't a PDF Folio can read.")
                }
                return document.pageCount
            }
            let all = 1...max(count, 1)
            var out: [Page] = []
            for number in (pages ?? all).clamped(to: all) {
                try Task.checkCancellation()
                let image = try await offPool { () throws -> CGImage in
                    // A fresh document per page: PDFDocument isn't safe to share across threads.
                    guard let page = PDFDocument(url: url)?.page(at: number - 1), let image = TextReader.render(page, dpi: 200) else {
                        throw IntelligenceError(.unsupportedInput, "Folio couldn't render page \(number) of \(url.lastPathComponent).")
                    }
                    return image
                }
                out.append(try await read(image))
            }
            return out
        }
        let image = try await offPool { () throws -> CGImage in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { throw IntelligenceError(.unsupportedInput, "\(url.lastPathComponent) isn't an image Folio can read.") }
            return image
        }
        return [try await read(image)]
    }

    // MARK: Spreadsheets

    /// Every table found in `inputs` as one workbook ("Table 1", "Table 2"…), written next to the
    /// first input as xlsx, or csv (tables stacked, a blank row between). Throws when there are none.
    public static func spreadsheet(from inputs: [URL], format: String) async throws -> URL {
        var tables: [[[String]]] = []
        for url in inputs { tables += try await read(url).flatMap(\.tables) }
        guard !tables.isEmpty else {
            throw IntelligenceError(
                .unsupportedInput, "Folio found no tables in \(inputs.count == 1 ? inputs[0].lastPathComponent : "these files").")
        }
        let first = inputs[0]
        let name = first.deletingPathExtension().lastPathComponent + " tables"
        let ext = format == "csv" ? "csv" : "xlsx"
        let data = try workbookData(tables, csv: ext == "csv")
        let folder = first.deletingLastPathComponent()
        var url = folder.appending(path: "\(name).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = folder.appending(path: "\(name) \(n).\(ext)")
            n += 1
        }
        try data.write(to: url, options: .withoutOverwriting)
        return url
    }

    static func workbookData(_ tables: [[[String]]], csv: Bool) throws -> Data {
        if csv {
            // Scanned text is untrusted: no cell may open as a live formula.
            let rows = tables.enumerated().flatMap { index, table in (index > 0 ? [[]] : []) + table }
            return Data(CSVCodec.write(rows: rows.map { $0.map(TableSheet.defused) }).utf8)
        }
        let sheets = tables.enumerated().map { index, rows in
            // Numbers stay numbers; anything that would read as a formula stays text.
            TableSheet.sheet(id: index + 1, name: "Table \(index + 1)", rows: rows.map { $0.map(cellInput) })
        }
        return try SpreadsheetFormat.xlsx.write(Workbook(sheets: sheets), values: [:])
    }

    /// OCR text as a cell input: kept as typed, except that formula-like starts (`TableSheet.defused`)
    /// and a leading apostrophe are forced to text. Plain numbers, negative ones included, stay numbers.
    static func cellInput(_ text: String) -> String {
        let safe = TableSheet.defused(text)
        return safe != text ? safe : text.hasPrefix("'") ? TableSheet.text(text) : text
    }

    // MARK: Markdown

    /// A GitHub table: the first row is the header; pipes and newlines in cells are escaped.
    public static func markdown(table rows: [[String]]) -> String {
        guard let header = rows.first else { return "" }
        let width = max(rows.map(\.count).max() ?? 0, 1)
        func line(_ cells: [String]) -> String {
            let padded = cells + Array(repeating: "", count: width - cells.count)
            return "| "
                + padded.map { $0.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: "<br>") }
                .joined(separator: " | ") + " |"
        }
        return ([line(header), "|" + Array(repeating: " --- |", count: width).joined()] + rows.dropFirst().map(line))
            .joined(separator: "\n")
    }

    /// Rows of cell text from cells that know their row and column ranges; a merged cell's text
    /// goes in its top-left slot.
    static func grid(_ cells: [(rows: ClosedRange<Int>, columns: ClosedRange<Int>, text: String)]) -> [[String]] {
        let height = (cells.map(\.rows.upperBound).max() ?? -1) + 1
        let width = (cells.map(\.columns.upperBound).max() ?? -1) + 1
        var grid = Array(repeating: Array(repeating: "", count: width), count: height)
        for cell in cells where cell.rows.lowerBound >= 0 && cell.columns.lowerBound >= 0 {
            grid[cell.rows.lowerBound][cell.columns.lowerBound] = cell.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return grid.filter { $0.contains { !$0.isEmpty } }
    }

    @available(macOS 26, *)
    static func page(from observations: [DocumentObservation]) -> Page {
        var blocks: [(top: CGFloat, markdown: String)] = []
        var tables: [[[String]]] = []
        for observation in observations {
            let document = observation.document
            var claimed: [CGRect] = []
            for table in document.tables {
                let rows = grid(
                    table.rows.joined().map { ($0.rowRange, $0.columnRange, $0.content.text.transcript) })
                guard !rows.isEmpty else { continue }
                let box = table.boundingRegion.normalizedPath.boundingBox
                claimed.append(box)
                tables.append(rows)
                blocks.append((box.maxY, markdown(table: rows)))
            }
            for list in document.lists {
                let box = list.boundingRegion.normalizedPath.boundingBox
                guard !claimed.contains(where: { $0.contains(CGPoint(x: box.midX, y: box.midY)) }) else { continue }
                claimed.append(box)
                let items = list.items.map { item in
                    (item.markerType == .decimal ? "1. " : "- ") + item.itemString.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                blocks.append((box.maxY, items.joined(separator: "\n")))
            }
            let title = document.title?.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            for paragraph in document.paragraphs {
                let box = paragraph.boundingRegion.normalizedPath.boundingBox
                // Text inside a table or list is already in it.
                guard !claimed.contains(where: { $0.contains(CGPoint(x: box.midX, y: box.midY)) }) else { continue }
                let text = paragraph.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                blocks.append((box.maxY, text == title ? "# " + text : text))
            }
        }
        // Vision's coordinates start at the bottom left: higher is earlier.
        let markdown = blocks.sorted { $0.top > $1.top }.map(\.markdown).joined(separator: "\n\n")
        return Page(markdown: markdown, tables: tables)
    }
}
