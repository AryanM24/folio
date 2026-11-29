import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioSheets
import SQLite3
import Testing

@testable import FolioConvert

@Suite("Tables from SQLite, JSON Lines, iCalendar, vCard and maps", .timeLimit(.minutes(1)))
struct TableImportTests {
    func write(_ text: String, to url: URL) throws { try Data(text.utf8).write(to: url) }
    func read(_ path: String?) throws -> String { try String(contentsOf: URL(fileURLWithPath: try #require(path)), encoding: .utf8) }
    func output(_ r: ConvertResult) throws -> URL { URL(fileURLWithPath: try #require(r.output)) }

    func makeDatabase(_ url: URL, rows: Int = 3) throws {
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
            PRAGMA journal_mode = WAL;
            CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT, score REAL, zip TEXT, photo BLOB);
            CREATE VIEW top AS SELECT name FROM people WHERE score > 5;
            """
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        for i in 1...rows {
            sqlite3_exec(
                db, "INSERT INTO people (name, score, zip, photo) VALUES ('P\(i)', \(Double(i) * 2.5), '0012\(i % 10)', x'00FF')", nil, nil,
                nil)
        }
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
    }

    @Test("SQLite: one sheet per table and view, and the file is never touched")
    func sqliteRead() async throws {
        let folder = try scratchFolder()
        let db = folder.appending(path: "shop.sqlite")
        try makeDatabase(db)
        let before = try Data(contentsOf: db)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        let attributes = try FileManager.default.attributesOfItem(atPath: db.path)[.modificationDate] as? Date

        let csv = await convert(db, to: .csv, into: folder.appending(path: "out"))
        #expect(csv.status == .ok, "\(String(describing: csv.error))")
        let dir = try output(csv)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["people.csv", "top.csv"])
        #expect(
            try String(contentsOf: dir.appending(path: "people.csv"), encoding: .utf8)
                == "id,name,score,zip,photo\r\n1,P1,2.5,00121,[2 bytes]\r\n2,P2,5,00122,[2 bytes]\r\n3,P3,7.5,00123,[2 bytes]\r\n")
        #expect(try String(contentsOf: dir.appending(path: "top.csv"), encoding: .utf8) == "name\r\nP3\r\n")

        let xlsx = await convert(db, to: .xlsx, into: folder.appending(path: "out"))
        #expect(xlsx.status == .ok)
        #expect(xlsx.verification?.passed == true)
        let info = await Engine.inspect(db)
        #expect(info.error == nil)
        _ = try await Engine.extract(db)

        // Byte-identical, same modification date, and no journal or WAL files left behind.
        #expect(try Data(contentsOf: db) == before)
        #expect(try FileManager.default.attributesOfItem(atPath: db.path)[.modificationDate] as? Date == attributes)
        let after = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted().filter { $0 != "out" }
        #expect(after == siblings, "before: \(siblings)")
    }

    @Test("SQLite stops at the row cap with a warning")
    func sqliteCap() throws {
        let folder = try scratchFolder()
        let db = folder.appending(path: "big.db")
        try makeDatabase(db, rows: SQLiteCodec.rowLimit + 5)
        let report = try SQLiteCodec.read(db)
        #expect(report.truncated.contains("people"))
        #expect(report.workbook.sheets[0].usedRange?.end.row == SQLiteCodec.rowLimit)
        // The editor reads the same bytes in memory.
        let fromBytes = try SpreadsheetFormat.sqlite.read(try Data(contentsOf: db))
        #expect(fromBytes.sheets.map(\.name) == ["people", "top"])
    }

    @Test("CSV → SQLite: one typed table per sheet")
    func csvToSQLite() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "items.csv")
        try write("name,qty,price\nApple,3,1.25\nPear,10,0.5\n", to: input)
        let result = await convert(input, to: .sqlite, into: folder)
        #expect(result.status == .ok, "\(String(describing: result.error))")
        #expect(result.verification?.passed == true)
        var db: OpaquePointer?
        sqlite3_open_v2(try output(result).path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT typeof(qty), typeof(price), sum(qty) FROM \"Sheet 1\"", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        #expect(sqlite3_step(statement) == SQLITE_ROW)
        #expect(String(cString: sqlite3_column_text(statement, 0)) == "integer")
        #expect(String(cString: sqlite3_column_text(statement, 1)) == "real")
        #expect(sqlite3_column_int(statement, 2) == 13)
    }

    @Test("JSON Lines ↔ sheets")
    func jsonl() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "log.jsonl")
        try write("{\"id\":1,\"msg\":\"hi\",\"ok\":true}\n\n{\"id\":2,\"msg\":\"00123\",\"extra\":[1,2]}\n", to: input)
        let csv = await convert(input, to: .csv, into: folder)
        #expect(csv.status == .ok, "\(String(describing: csv.error))")
        #expect(try read(csv.output) == "id,msg,ok,extra\r\n1,hi,TRUE\r\n2,00123,,\"[1,2]\"\r\n")
        let back = await convert(try output(csv), to: .jsonl, into: folder.appending(path: "out"))
        #expect(back.status == .ok)
        #expect(back.verification?.passed == true)
        #expect(try read(back.output).hasPrefix("{\"id\":1,\"msg\":\"hi\",\"ok\":true,\"extra\":null}\n"))
        let bad = folder.appending(path: "bad.ndjson")
        try write("{\"a\":1}\nnot json\n", to: bad)
        let failed = await convert(bad, to: .csv, into: folder)
        #expect(failed.error?.code == .corruptInput)
        #expect(failed.error?.message.contains("Line 2") == true)
    }

    @Test("iCalendar: folded lines, escapes, TZID and all-day events; CSV back to ICS")
    func ics() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "cal.ics")
        let ics = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VEVENT", "UID:a1", "SUMMARY:Team sync\\, weekly",
            "DESCRIPTION:Line one\\nline two that is long enough that a calendar app folds it",
            "  onto a second line", "DTSTART;TZID=America/New_York:20260105T090000", "DTEND;TZID=America/New_York:20260105T093000",
            "RRULE:FREQ=WEEKLY;BYDAY=MO", "BEGIN:VALARM", "SUMMARY:not the event", "END:VALARM", "END:VEVENT",
            "BEGIN:VEVENT", "UID:a2", "SUMMARY:Holiday", "DTSTART;VALUE=DATE:20260704", "END:VEVENT", "END:VCALENDAR",
        ].joined(separator: "\r\n")
        try write(ics, to: input)
        let csv = await convert(input, to: .csv, into: folder)
        #expect(csv.status == .ok, "\(String(describing: csv.error))")
        let rows = CSVCodec.rows(try read(csv.output), delimiter: UInt8(ascii: ","))
        #expect(rows[0] == ICSCodec.header)
        #expect(rows[1][0] == "Team sync, weekly")
        #expect(rows[1][1] == "2026-01-05T09:00:00-05:00")
        #expect(rows[1][4] == "America/New_York")
        #expect(rows[1][6] == "Line one\nline two that is long enough that a calendar app folds it onto a second line")
        #expect(rows[1][7] == "FREQ=WEEKLY;BYDAY=MO")
        #expect(rows[2][0] == "Holiday" && rows[2][1] == "2026-07-04" && rows[2][3] == "TRUE")

        let back = await convert(try output(csv), to: .ics, into: folder.appending(path: "out"))
        #expect(back.status == .ok, "\(String(describing: back.error))")
        let text = try read(back.output)
        #expect(text.contains("DTSTART:20260105T140000Z"))
        #expect(text.contains("DTSTART;VALUE=DATE:20260704"))
        #expect(text.contains("SUMMARY:Team sync\\, weekly"))
        #expect(text.split(separator: "\r\n").allSatisfy { $0.utf8.count <= 75 })
    }

    @Test("iCalendar: a TZID macOS doesn't know takes its offset from the file's VTIMEZONE")
    func icsTimeZoneRules() {
        let ics = [
            "BEGIN:VCALENDAR", "VERSION:2.0",
            "BEGIN:VTIMEZONE", "TZID:Our Eastern",
            "BEGIN:STANDARD", "DTSTART:19701101T020000", "RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU", "TZOFFSETFROM:-0400",
            "TZOFFSETTO:-0500", "END:STANDARD",
            "BEGIN:DAYLIGHT", "DTSTART:19700308T020000", "RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU", "TZOFFSETFROM:-0500",
            "TZOFFSETTO:-0400", "END:DAYLIGHT", "END:VTIMEZONE",
            "BEGIN:VTIMEZONE", "TZID:Our Europe",
            "BEGIN:STANDARD", "DTSTART:19701025T030000", "RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU", "TZOFFSETTO:+0100",
            "END:STANDARD",
            "BEGIN:DAYLIGHT", "DTSTART:19700329T020000", "RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU", "TZOFFSETTO:+0200",
            "END:DAYLIGHT", "END:VTIMEZONE",
            "BEGIN:VTIMEZONE", "TZID:Fixed", "BEGIN:STANDARD", "DTSTART:19700101T000000", "TZOFFSETTO:+0530", "END:STANDARD",
            "END:VTIMEZONE",
            "BEGIN:VEVENT", "DTSTART;TZID=Our Eastern:20260115T090000", "DTEND;TZID=Our Eastern:20260715T090000", "END:VEVENT",
            "BEGIN:VEVENT", "DTSTART;TZID=Our Europe:20260328T120000", "DTEND;TZID=Our Europe:20260330T120000", "END:VEVENT",
            "BEGIN:VEVENT", "DTSTART;TZID=Fixed:20260601T080000", "DTEND;TZID=Nowhere:20260601T090000", "END:VEVENT",
            "END:VCALENDAR",
        ].joined(separator: "\r\n")
        let sheet = ICSCodec.read(Data(ics.utf8)).sheets[0]
        func cell(_ a1: String) -> String { sheet[CellRef(a1: a1)!] }
        #expect(cell("B2") == "2026-01-15T09:00:00-05:00" && cell("C2") == "2026-07-15T09:00:00-04:00")
        #expect(cell("B3") == "2026-03-28T12:00:00+01:00" && cell("C3") == "2026-03-30T12:00:00+02:00")
        #expect(cell("B4") == "2026-06-01T08:00:00+05:30")
        #expect(cell("C4") == "2026-06-01T09:00:00")  // no rules and no system zone: left as local time
        #expect(cell("E2") == "Our Eastern")
    }

    @Test("Text from an untrusted source can't become a formula in CSV")
    func formulaInjection() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "evil.ics")
        let ics = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "BEGIN:VEVENT", "UID:a1", "SUMMARY:=HYPERLINK(\"http://x\")",
            "LOCATION:@SUM(A1)", "DESCRIPTION:-2+3", "DTSTART;VALUE=DATE:20260704", "END:VEVENT", "END:VCALENDAR",
        ].joined(separator: "\r\n")
        try write(ics, to: input)
        let csv = await convert(input, to: .csv, into: folder)
        #expect(csv.status == .ok, "\(String(describing: csv.error))")
        let fields = CSVCodec.rows(try read(csv.output), delimiter: UInt8(ascii: ","))[1]
        #expect(fields.contains("'=HYPERLINK(\"http://x\")"))
        #expect(fields.contains("'@SUM(A1)"))
        #expect(fields.contains("'-2+3"))
        #expect(!fields.contains { $0.hasPrefix("=") || $0.hasPrefix("@") })
    }

    @Test("vCard through Contacts, and CSV back to vCard")
    func vcard() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "people.vcf")
        try write(
            "BEGIN:VCARD\r\nVERSION:3.0\r\nN:Lovelace;Ada;;;\r\nFN:Ada Lovelace\r\nORG:Analytical\r\nEMAIL;TYPE=WORK:ada@example.com\r\nTEL:+44 20 1234\r\nEND:VCARD\r\n",
            to: input)
        let csv = await convert(input, to: .csv, into: folder)
        #expect(csv.status == .ok, "\(String(describing: csv.error))")
        let rows = CSVCodec.rows(try read(csv.output), delimiter: UInt8(ascii: ","))
        #expect(rows[1][0] == "Ada Lovelace" && rows[1][3] == "Analytical" && rows[1][5] == "ada@example.com")
        let back = await convert(try output(csv), to: .vcf, into: folder.appending(path: "out"))
        #expect(back.status == .ok, "\(String(describing: back.error))")
        let text = try read(back.output)
        #expect(text.contains("Lovelace") && text.contains("ada@example.com"))
    }

    @Test("GPX → GeoJSON → GPX keeps coordinates to 1e-7, tracks and times; KMZ reads")
    func geo() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "ride.gpx")
        try write(
            """
            <?xml version="1.0"?>
            <gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1">
              <wpt lat="47.6445123" lon="-122.3456789"><ele>12.5</ele><name>Start &amp; end</name></wpt>
              <trk><name>Loop</name><trkseg>
                <trkpt lat="47.1000001" lon="-122.1000001"><ele>10</ele><time>2026-01-05T09:00:00Z</time></trkpt>
                <trkpt lat="47.1000002" lon="-122.1000002"><time>2026-01-05T09:00:05Z</time></trkpt>
              </trkseg></trk>
            </gpx>
            """, to: input)
        let geojson = await convert(input, to: .geojson, into: folder)
        #expect(geojson.status == .ok, "\(String(describing: geojson.error))")
        let back = await convert(try output(geojson), to: .gpx, into: folder.appending(path: "out"))
        #expect(back.status == .ok, "\(String(describing: back.error))")
        let a = try GeoTable.gpx(try Data(contentsOf: input)), b = try GeoTable.gpx(try Data(contentsOf: try output(back)))
        #expect(a.count == 3 && b.count == 3)
        for (p, q) in zip(a, b) {
            #expect(abs(Double(p.lat)! - Double(q.lat)!) < 1e-7 && abs(Double(p.lon)! - Double(q.lon)!) < 1e-7)
            #expect(p.type == q.type && p.time == q.time && p.track == q.track && p.name == q.name)
        }

        let kml = await convert(input, to: .kml, into: folder)
        #expect(kml.status == .ok)
        // A KMZ is that KML zipped.
        let kmz = folder.appending(path: "ride.kmz")
        try LibArchive.create([try output(kml)], to: kmz, format: .zip)
        let fromKMZ = await convert(kmz, to: .csv, into: folder.appending(path: "kmz"))
        #expect(fromKMZ.status == .ok, "\(String(describing: fromKMZ.error))")
        #expect(try read(fromKMZ.output).contains("47.6445123,-122.3456789,12.5"))

        let csv = folder.appending(path: "pts.csv")
        try write("name,lat,lng\nA,1.5,2.5\nB,x,3\n", to: csv)
        let gpx = await convert(csv, to: .gpx, into: folder.appending(path: "csv"))
        #expect(gpx.status == .ok)
        #expect(try read(gpx.output).contains("<wpt lat=\"1.5\" lon=\"2.5\"><name>A</name></wpt>"))
        #expect(try read(gpx.output).components(separatedBy: "<wpt").count == 2)  // B has no number for lat
    }

    @Test("CSV dialects: semicolons and UTF-16 with a BOM")
    func csvDialects() {
        let semicolon = CSVCodec.read(Data("a;b;c\n1;2,5;3\n".utf8)).sheets[0]
        #expect(semicolon[CellRef(row: 1, col: 1)] == "2,5")
        var utf16 = Data([0xFF, 0xFE])
        utf16.append("name\tqty\nÄpfel\t3\n".data(using: .utf16LittleEndian)!)
        let sheet = CSVCodec.read(utf16).sheets[0]
        #expect(sheet[CellRef(row: 1, col: 0)] == "Äpfel")
        #expect(sheet[CellRef(row: 1, col: 1)] == "3")
    }

    @Test("Every new table source lists targets")
    func targets() {
        for format in SheetImport.formats {
            #expect(SheetConverter.targets(from: format).contains { $0.to == .xlsx }, "\(format)")
        }
        #expect(SheetConverter.targets(from: .csv).map(\.to).contains(.ics))
        #expect(SheetConverter.targets(from: .gpx).map(\.to).contains(.kml))
        #expect(SheetConverter.targets(from: .json).map(\.to).contains(.toml))
    }

    @Test("A cell can't add its own iCalendar lines")
    func icsLineBreaks() {
        let rows = [["Summary", "Start", "Recurrence"], ["Talk\rLOCATION:evil", "2026-01-05", "FREQ=DAILY\nATTACH:evil"]]
        let lines = String(decoding: ICSCodec.write(rows), as: UTF8.self).components(separatedBy: "\r\n")
        #expect(!lines.contains { $0.hasPrefix("LOCATION") || $0.hasPrefix("ATTACH") })
        #expect(lines.contains("SUMMARY:Talk\\nLOCATION:evil"))
        #expect(lines.contains("RRULE:FREQ=DAILYATTACH:evil"))
    }

    @Test("Coordinates must be finite decimal numbers")
    func geoNumbers() {
        #expect(GeoTable.number(" 51.5 ") == "51.5")
        #expect(GeoTable.number("-1e-7") == "-1e-7")
        for bad in ["nan", "inf", "-infinity", "0x1p3", "north"] { #expect(GeoTable.number(bad) == "", "\(bad)") }
    }

    @Test("CSV to TSV is lossless; only a workbook loses formulas")
    func plainTableFidelity() {
        func target(_ from: Format, _ to: Format) -> Target? { SheetConverter.targets(from: from).first { $0.to == to } }
        #expect(target(.csv, .tsv)?.fidelity == .lossless)
        #expect(target(.tsv, .csv)?.fidelity == .lossless)
        #expect(target(.xlsx, .csv)?.drops == ["formulas", "formatting"])
        #expect(target(.json, .csv)?.notes == "Numbers and text are no longer told apart.")
    }
}
