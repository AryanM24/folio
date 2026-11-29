import FolioSheets
import Foundation

/// Files that read as tables: xls (BIFF8), SQLite, JSON Lines, iCalendar, vCard, GPX, KML (and KMZ) and GeoJSON.
///
/// `SheetConverter.read(_:as:)` routes these formats here; this file turns them into a `Workbook` and the sheet
/// codecs do the rest. Every reader is blocking: callers run it off the concurrency pool.
nonisolated enum SheetImport {
    static let formats: Set<Format> = [.xls, .sqlite, .jsonl, .ics, .vcf, .gpx, .kml, .geojson]

    /// What reading left behind, for the outcome.
    struct Notes {
        var dropped: [String] = []
        var warnings: [String] = []
    }

    static func workbook(_ url: URL, as format: Format) throws -> Workbook { try read(url, as: format).workbook }

    static func read(_ url: URL, as format: Format) throws -> (workbook: Workbook, notes: Notes) {
        var notes = Notes()
        if format == .sqlite {
            // Opened in place, read-only and immutable: the database is never copied, locked or changed.
            do {
                let report = try SQLiteCodec.read(url)
                if !report.truncated.isEmpty {
                    notes.warnings.append(
                        "Only the first \(SQLiteCodec.rowLimit) rows of \(report.truncated.joined(separator: ", ")) were read.")
                }
                if !report.skipped.isEmpty { notes.warnings.append("Couldn't read \(report.skipped.joined(separator: ", ")).") }
                notes.dropped = ["column types", "indexes and constraints", "binary data"]
                return (report.workbook, notes)
            } catch {
                throw ConvertError(.corruptInput, error.localizedDescription)
            }
        }
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch {
            throw ConvertError(.notFound, "Couldn't read \(url.lastPathComponent).")
        }
        switch format {
        case .xls:
            do {
                let report = try XLSReader.readReport(data)
                if report.formulaValuesOnly > 0 {
                    notes.dropped.append("formulas")
                    notes.warnings.append("\(report.formulaValuesOnly) formulas came across as their last calculated values.")
                }
                if report.skippedSheets > 0 { notes.dropped.append("chart and macro sheets") }
                notes.dropped.append("formatting")
                return (report.workbook, notes)
            } catch .encrypted {
                throw ConvertError(.encrypted, XLSReader.Failure.encrypted.localizedDescription)
            } catch {
                throw ConvertError(.corruptInput, error.localizedDescription)
            }
        case .jsonl:
            return (try JSONSheet.workbook(lines: data), notes)
        case .ics:
            return (ICSCodec.read(data), notes)
        case .vcf:
            do { return (try VCardCodec.read(data), notes) } catch { throw ConvertError(.corruptInput, error.localizedDescription) }
        case .gpx:
            return (GeoTable.workbook(try GeoTable.gpx(data)), notes)
        case .geojson:
            return (GeoTable.workbook(try GeoTable.geojson(data)), notes)
        case .kml:
            let kml = data.starts(with: [0x50, 0x4B, 0x03, 0x04]) ? try unzipKML(url) : data
            return (GeoTable.workbook(try GeoTable.kml(kml)), notes)
        default:
            throw ConvertError(.unsupportedInput, "Folio can't read \(format.title) files as tables.")
        }
    }

    /// A KMZ is a zip with the KML inside (usually doc.kml); extracted with Archive's safety rules and limits.
    static func unzipKML(_ url: URL) throws -> Data {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "folio-kmz-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        try LibArchive.extract(url, format: .zip, to: staging)
        let files = (fm.enumerator(at: staging, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension.lowercased() == "kml" }
            .sorted { ($0.lastPathComponent == "doc.kml" ? 0 : 1, $0.path) < ($1.lastPathComponent == "doc.kml" ? 0 : 1, $1.path) }
        guard let kml = files.first else { throw ConvertError(.corruptInput, "This KMZ has no KML file inside.") }
        return try Data(contentsOf: kml)
    }

    // MARK: Writing records

    /// Formats that hold records, not grids: Folio maps columns to fields by name.
    static let records: [Format] = [.ics, .vcf, .gpx, .kml, .geojson]

    static func writeRecords(_ rows: [[String]], as format: Format) throws -> Data {
        switch format {
        case .ics: return ICSCodec.write(rows)
        case .vcf:
            do { return try VCardCodec.write(rows) } catch { throw ConvertError(.internal, error.localizedDescription) }
        case .gpx: return Data(GeoTable.gpx(try GeoTable.points(rows)).utf8)
        case .kml: return Data(GeoTable.kml(try GeoTable.points(rows)).utf8)
        case .geojson: return Data(GeoTable.geojson(try GeoTable.points(rows)).utf8)
        default: throw ConvertError(.unsupportedPair, "\(format.title) isn't a record format.")
        }
    }

    static func notes(for format: Format) -> String {
        switch format {
        case .ics: "Columns are matched by name: Summary, Start, End, Location, Description, Recurrence, All day."
        case .vcf: "Columns are matched by name: Name, First name, Last name, Organization, Email, Phone, URL, Birthday."
        default: "Columns are matched by name: Latitude, Longitude, Elevation, Time, Name, Type, Track."
        }
    }
}
