import Testing

@testable import FolioSheets

@Suite("Excel 97–2003 (.xls)")
struct XLSTests {
    static let strings = ["Name", "Qty", "Ünïcødé ✓", "00123", "A shared string long enough to be split across a CONTINUE record"]

    static func sample(encrypted: Bool = false, date1904: Bool = false) -> [UInt8] {
        XLSWriter.workbook(
            sheets: [
                (
                    "Data",
                    [
                        (0, 0, .sst(0)), (0, 1, .sst(1)), (1, 0, .sst(2)), (1, 1, .number(2.5)),
                        (2, 0, .sst(3)), (2, 1, .rk(100 << 2 | 2)),  // integer RK 100
                        (3, 0, .sst(4)), (3, 1, .rk(12345 << 2 | 3)),  // integer RK 123.45 (÷100)
                        (4, 0, .bool(true)), (4, 1, .error(0x07)),
                        (5, 0, .formulaNumber(42)), (5, 1, .formulaString("from a formula")),
                        (6, 0, .number(45658, xf: 1)), (6, 1, .number(45658, xf: 2)),
                        (7, 0, .mulRK([1 << 2 | 2, 2 << 2 | 2, 3 << 2 | 2])),
                    ]
                ),
                ("Second", [(0, 0, .sst(0))]),
            ], strings: strings, encrypted: encrypted, date1904: date1904)
    }

    func cell(_ wb: Workbook, _ a1: String, sheet: Int = 0) -> String { wb.sheets[sheet][CellRef(a1: a1)!] }

    @Test("Values, shared strings, RK numbers, cached formula results and dates")
    func values() throws {
        let report = try XLSReader.readReport(XLSWriter.compoundFile(Self.sample()))
        let wb = report.workbook
        #expect(wb.sheets.map(\.name) == ["Data", "Second"])
        #expect(cell(wb, "A1") == "Name")
        #expect(cell(wb, "A2") == "Ünïcødé ✓")
        #expect(cell(wb, "B2") == "2.5")
        #expect(cell(wb, "A3") == "'00123")  // stays text
        #expect(cell(wb, "B3") == "100")
        #expect(cell(wb, "A4") == Self.strings[4])
        #expect(cell(wb, "B4") == "123.45")
        #expect(cell(wb, "A5") == "TRUE")
        #expect(cell(wb, "B5") == "#DIV/0!")
        #expect(cell(wb, "A6") == "42")
        #expect(cell(wb, "B6") == "from a formula")
        #expect(cell(wb, "A7") == "45658")
        #expect(wb.sheets[0].style(at: CellRef(a1: "A7")!).numberFormat == .date)
        #expect(wb.sheets[0].style(at: CellRef(a1: "B7")!).numberFormat == .date)  // custom yyyy-mm-dd
        #expect([cell(wb, "A8"), cell(wb, "B8"), cell(wb, "C8")] == ["1", "2", "3"])
        #expect(cell(wb, "A1", sheet: 1) == "Name")
        #expect(report.formulas == 2)
    }

    @Test("Round trip to xlsx keeps every value and the date")
    func toXLSX() throws {
        let wb = try SpreadsheetFormat.xls.read(XLSWriter.compoundFile(Self.sample()))
        let engine = FormulaEngine()
        engine.recalculateAll(wb)
        let back = try SpreadsheetFormat.xlsx.read(try SpreadsheetFormat.xlsx.write(wb, values: engine.values))
        for (a, b) in zip(wb.sheets, back.sheets) {
            #expect(a.cells == b.cells)
        }
        #expect(back.sheets[0].style(at: CellRef(a1: "A7")!).numberFormat == .date)
    }

    @Test("1904 dates move to the 1900 system")
    func date1904() throws {
        let wb = try XLSReader.read(XLSWriter.compoundFile(Self.sample(date1904: true)))
        #expect(cell(wb, "A7") == "47120")
        #expect(cell(wb, "B2") == "2.5")  // plain numbers aren't shifted
    }

    @Test("A password-protected workbook is refused as encrypted")
    func encrypted() {
        #expect(throws: XLSReader.Failure.encrypted) { try XLSReader.read(XLSWriter.compoundFile(Self.sample(encrypted: true))) }
    }

    @Test("Damaged files fail cleanly")
    func damaged() {
        #expect(throws: XLSReader.Failure.self) { try XLSReader.read(XLSWriter.compoundFile([1, 2, 3])) }
        #expect(throws: XLSReader.Failure.self) { try XLSReader.read(XLSWriter.compoundFile(Self.sample(), name: "Other")) }
        #expect(throws: XLSReader.Failure.self) { try XLSReader.read(XLSWriter.truncated(XLSWriter.compoundFile(Self.sample()), by: 4000)) }
    }

    @Test("xls is read-only: it opens but never saves over itself")
    func readOnly() {
        #expect(SpreadsheetFormat(fileExtension: "xls") == .xls)
        #expect(SpreadsheetFormat.xls.isReadOnly)
        #expect(!SpreadsheetFormat.xlsx.isReadOnly)
        #expect(!SpreadsheetDocument.writableContentTypes.contains(SpreadsheetFormat.xls.type))
        #expect(!SpreadsheetDocument.writableContentTypes.contains(SpreadsheetFormat.sqlite.type))
        #expect(throws: (any Error).self) { try SpreadsheetFormat.xls.write(Workbook(), values: [:]) }
    }
}
