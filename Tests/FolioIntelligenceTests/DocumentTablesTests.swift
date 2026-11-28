import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioSheets
import Testing

@testable import FolioIntelligence

@Suite("Tables from scans")
struct DocumentTablesTests {
    static let rows = [["Item", "Qty", "Price"], ["Apples", "3", "1.20"], ["Pears", "12", "4.50"], ["Plums", "7", "2.75"]]

    /// A printed-looking table: ruled cells with black text on white, 200 dpi-ish.
    static func tableImage() -> CGImage {
        let cellWidth = 260, cellHeight = 70, margin = 60
        let width = margin * 2 + cellWidth * 3, height = margin * 2 + cellHeight * rows.count + 90
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let title = NSAttributedString(string: "Fruit order", attributes: [.font: NSFont.boldSystemFont(ofSize: 40)])
        title.draw(at: CGPoint(x: margin, y: height - margin - 40))
        context.setStrokeColor(.black)
        context.setLineWidth(2)
        let top = height - margin - 90
        for (r, row) in rows.enumerated() {
            for (c, text) in row.enumerated() {
                let rect = CGRect(x: margin + c * cellWidth, y: top - (r + 1) * cellHeight, width: cellWidth, height: cellHeight)
                context.stroke(rect)
                let font = r == 0 ? NSFont.boldSystemFont(ofSize: 30) : NSFont.systemFont(ofSize: 30)
                NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
                    .draw(at: CGPoint(x: rect.minX + 16, y: rect.minY + 18))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    @Test func markdownTablesEscapeAndPad() {
        let table = DocumentTables.markdown(table: [["A", "B|C"], ["1"], ["two\nlines", "x"]])
        #expect(table == "| A | B\\|C |\n| --- | --- |\n| 1 |  |\n| two<br>lines | x |")
        #expect(DocumentTables.markdown(table: []) == "")
    }

    @Test func mergedCellsGoInTheirTopLeftSlot() {
        let grid = DocumentTables.grid([
            (0...0, 0...1, "Header"), (1...1, 0...0, " a "), (1...1, 1...1, "b"), (2...2, 0...0, ""),
        ])
        #expect(grid == [["Header", ""], ["a", "b"]])
    }

    @Test func workbooksKeepNumbersAndDefuseFormulas() throws {
        let data = try DocumentTables.workbookData([[["Name", "Total"], ["=HYPERLINK(\"x\")", "42"]]], csv: false)
        let sheet = try SpreadsheetFormat.xlsx.read(data).sheets[0]
        #expect(sheet.name == "Table 1")
        #expect(sheet[CellRef(row: 1, col: 1)] == "42")
        #expect(sheet[CellRef(row: 1, col: 0)].hasPrefix("'="))
        let csv = String(decoding: try DocumentTables.workbookData([[["a", "b"]], [["c"]]], csv: true), as: UTF8.self)
        #expect(csv.components(separatedBy: .newlines).filter { !$0.isEmpty } == ["a,b", "c"])
    }

    /// Scanned text is untrusted: nothing in it may open as a live formula (CSV injection), but
    /// signed amounts stay numbers.
    @Test func scannedCellsNeverBecomeFormulas() throws {
        let attack = ["=1+1", "@SUM(A1)", "-12.5", "+cmd|' /C calc'!A0", "+3", "\tx", "plain"]
        #expect(attack.map(TableSheet.defused) == ["'=1+1", "'@SUM(A1)", "-12.5", "'+cmd|' /C calc'!A0", "+3", "'\tx", "plain"])

        let csv = String(decoding: try DocumentTables.workbookData([[attack]], csv: true), as: UTF8.self)
        let cells = CSVCodec.rows(csv, delimiter: UInt8(ascii: ","))[0]
        #expect(cells == ["'=1+1", "'@SUM(A1)", "-12.5", "'+cmd|' /C calc'!A0", "+3", "'\tx", "plain"])

        let sheet = try SpreadsheetFormat.xlsx.read(try DocumentTables.workbookData([[attack]], csv: false)).sheets[0]
        for (c, text) in attack.enumerated() {
            let input = sheet[CellRef(row: 0, col: c)]
            if ["-12.5", "+3", "plain"].contains(text) {
                #expect(input == text || Double(input) == Double(text))  // "+3" is saved as the number 3
            } else {
                #expect(!input.hasPrefix("="), "\(text) became a formula")
                #expect(input.hasPrefix("'") || CellValue.literal(input) == .text(input), "\(text) isn't text")
            }
        }
        #expect(sheet[CellRef(row: 0, col: 2)] == "-12.5")
    }

    @Test(.enabled(if: DocumentTables.isAvailable, "needs macOS 26"), .timeLimit(.minutes(2)))
    func readsAPrintedTable() async throws {
        let page = try await DocumentTables.read(Self.tableImage())
        let table = try #require(page.tables.first)
        let cells = table.joined().map { $0.lowercased() }
        for word in ["item", "apples", "pears", "12", "4.50"] { #expect(cells.contains(word), "missing \(word)") }
        #expect(page.markdown.contains("| --- |"))
        #expect(page.markdown.contains("Fruit order"))
    }

    @Test(.enabled(if: DocumentTables.isAvailable, "needs macOS 26"), .timeLimit(.minutes(2)))
    func writesASpreadsheetNextToTheScan() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-tables-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let scan = folder.appending(path: "order.png")
        let png = NSBitmapImageRep(cgImage: Self.tableImage()).representation(using: .png, properties: [:])!
        try png.write(to: scan)
        let output = try await DocumentTables.spreadsheet(from: [scan], format: "xlsx")
        #expect(output.lastPathComponent == "order tables.xlsx")
        let sheet = try SpreadsheetFormat.xlsx.read(try Data(contentsOf: output)).sheets[0]
        #expect(sheet.cells.values.contains { $0.localizedCaseInsensitiveContains("Plums") })

        let blank = folder.appending(path: "blank.png")
        let empty = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try empty.representation(using: .png, properties: [:])!.write(to: blank)
        await #expect(throws: IntelligenceError.self) { try await DocumentTables.spreadsheet(from: [blank], format: "csv") }
    }

    @Test(.enabled(if: !DocumentTables.isAvailable)) func olderSystemsSayItNeedsMacOS26() async {
        let error = await #expect(throws: IntelligenceError.self) { try await DocumentTables.read(Self.tableImage()) }
        #expect(error?.message.contains("macOS 26") == true)
    }
}
