public import Foundation
import SQLite3

/// SQLite databases as workbooks, through the system libsqlite3: one sheet per table or view, read-only.
///
/// Reading never changes the file: it's opened `immutable` and read-only (so no journal or WAL file is touched),
/// or deserialized from memory. Folio only runs its own fixed queries; the schema isn't trusted, and every table
/// stops at ``rowLimit`` rows. Writing makes a new database with one table per sheet.
public nonisolated enum SQLiteCodec {
    public static let rowLimit = 100_000

    public enum Failure: Error, LocalizedError {
        case unreadable(String)
        public var errorDescription: String? {
            switch self {
            case .unreadable(let why): "This SQLite database can't be read: \(why)"
            }
        }
    }

    public struct Report: Sendable {
        public var workbook: Workbook
        /// Tables cut at ``rowLimit`` rows.
        public var truncated: [String]
        /// Tables that couldn't be read (virtual tables whose module isn't available, for example).
        public var skipped: [String]
    }

    public static func isDatabase(_ data: Data) -> Bool { data.prefix(16).elementsEqual(Array("SQLite format 3\0".utf8)) }

    /// Opens the file at `url` read-only and immutable.
    public static func read(_ url: URL) throws(Failure) -> Report {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw .unreadable("bad path") }
        components.query = "mode=ro&immutable=1"
        var db: OpaquePointer?
        let uri = components.string ?? url.absoluteString
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let db else {
            defer { sqlite3_close(db) }
            throw .unreadable(db.map { String(cString: sqlite3_errmsg($0)) } ?? "it couldn't be opened")
        }
        defer { sqlite3_close(db) }
        return try read(db)
    }

    /// Reads a database from bytes, entirely in memory.
    public static func read(_ data: Data) throws(Failure) -> Report {
        var db: OpaquePointer?
        guard sqlite3_open_v2(":memory:", &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            throw .unreadable("SQLite couldn't start")
        }
        defer { sqlite3_close(db) }
        guard let buffer = sqlite3_malloc64(UInt64(max(data.count, 1))) else { throw .unreadable("out of memory") }
        data.withUnsafeBytes { raw in
            if let base = raw.baseAddress { buffer.copyMemory(from: base, byteCount: data.count) }
        }
        // A WAL-mode header can't open in memory; this copy (never the file) is marked as a rollback-journal database.
        let bytes = buffer.assumingMemoryBound(to: UInt8.self)
        if data.count >= 20, bytes[18] == 2, bytes[19] == 2 { (bytes[18], bytes[19]) = (1, 1) }
        let flags = UInt32(SQLITE_DESERIALIZE_READONLY | SQLITE_DESERIALIZE_FREEONCLOSE)
        guard
            sqlite3_deserialize(db, "main", buffer.assumingMemoryBound(to: UInt8.self), Int64(data.count), Int64(data.count), flags)
                == SQLITE_OK
        else { throw .unreadable(String(cString: sqlite3_errmsg(db))) }
        return try read(db)
    }

    static func read(_ db: OpaquePointer) throws(Failure) -> Report {
        sqlite3_exec(db, "PRAGMA trusted_schema = OFF; PRAGMA query_only = ON;", nil, nil, nil)
        var objects: [String] = []
        try query(
            db, "SELECT name FROM sqlite_master WHERE type IN ('table', 'view') AND name NOT LIKE 'sqlite_%' ORDER BY type = 'view', rowid"
        ) {
            objects.append(text($0, 0))
        }
        var sheets: [Sheet] = []
        var used = Set<String>()
        var truncated: [String] = [], skipped: [String] = []
        for name in objects {
            var rows: [[String]] = []
            do {
                let quoted = "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                try query(db, "SELECT * FROM \(quoted) LIMIT \(rowLimit + 1)") { statement in
                    if rows.isEmpty {
                        rows.append(
                            (0..<sqlite3_column_count(statement)).map {
                                TableSheet.text(String(cString: sqlite3_column_name(statement, $0)))
                            })
                    }
                    rows.append((0..<sqlite3_column_count(statement)).map { cell(statement, $0) })
                }
            } catch {
                skipped.append(name)
                continue
            }
            if rows.count > rowLimit + 1 {
                rows.removeLast()
                truncated.append(name)
            }
            sheets.append(TableSheet.sheet(id: sheets.count, name: TableSheet.uniqueName(name, in: &used), rows: rows))
        }
        return Report(workbook: Workbook(sheets: sheets), truncated: truncated, skipped: skipped)
    }

    static func cell(_ statement: OpaquePointer, _ i: Int32) -> String {
        switch sqlite3_column_type(statement, i) {
        case SQLITE_INTEGER:
            let n = sqlite3_column_int64(statement, i)
            // Beyond 2^53 a double can't hold it, so it stays text.
            return abs(n) < 1 << 53 ? String(n) : TableSheet.text(String(n))
        case SQLITE_FLOAT: return TableSheet.number(sqlite3_column_double(statement, i))
        case SQLITE_TEXT: return TableSheet.text(text(statement, i))
        case SQLITE_BLOB: return "[\(sqlite3_column_bytes(statement, i)) bytes]"
        default: return ""
        }
    }

    static func text(_ statement: OpaquePointer, _ i: Int32) -> String {
        sqlite3_column_text(statement, i).map { String(cString: $0) } ?? ""
    }

    static func query(_ db: OpaquePointer, _ sql: String, row: (OpaquePointer) -> Void) throws(Failure) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw .unreadable(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return }
            guard step == SQLITE_ROW else { throw .unreadable(String(cString: sqlite3_errmsg(db))) }
            row(statement)
        }
    }

    // MARK: Writing

    /// Writes a new database at `url` (which must not exist): one table per entry, the first row as column names.
    /// Columns that hold only whole numbers are INTEGER, only numbers REAL, anything else TEXT.
    public static func write(_ tables: [(name: String, rows: [[CellValue]])], to url: URL) throws(Failure) {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_EXCLUSIVE, nil) == SQLITE_OK,
            let db
        else {
            defer { sqlite3_close(db) }
            throw .unreadable("the database couldn't be created")
        }
        defer { sqlite3_close(db) }
        func exec(_ sql: String) throws(Failure) {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw .unreadable(String(cString: sqlite3_errmsg(db))) }
        }
        func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

        try exec("PRAGMA journal_mode = OFF; BEGIN")
        var usedTables = Set<String>()
        for table in tables {
            let header = table.rows.first ?? []
            let body = table.rows.dropFirst()
            let width = table.rows.map(\.count).max() ?? 0
            guard width > 0 else { continue }
            var usedColumns = Set<String>()
            let columns = (0..<width).map { c -> String in
                var name = c < header.count ? display(header[c]) : ""
                if name.isEmpty { name = "column \(c + 1)" }
                var unique = name
                var n = 2
                while usedColumns.contains(unique.lowercased()) {
                    unique = "\(name) \(n)"
                    n += 1
                }
                usedColumns.insert(unique.lowercased())
                return unique
            }
            let types = (0..<width).map { c -> String in
                let values = body.compactMap { c < $0.count ? $0[c] : nil }.filter { !$0.isEmpty }
                guard !values.isEmpty, values.allSatisfy(\.isNumber) else { return "TEXT" }
                let whole = values.allSatisfy { if case .number(let n) = $0 { n == n.rounded() && abs(n) < 1e15 } else { false } }
                return whole ? "INTEGER" : "REAL"
            }
            var name = table.name
            var n = 2
            while usedTables.contains(name.lowercased()) {
                name = "\(table.name) \(n)"
                n += 1
            }
            usedTables.insert(name.lowercased())
            let definition = zip(columns, types).map { "\(quote($0)) \($1)" }.joined(separator: ", ")
            try exec("CREATE TABLE \(quote(name)) (\(definition))")

            var statement: OpaquePointer?
            let placeholders = Array(repeating: "?", count: width).joined(separator: ", ")
            guard sqlite3_prepare_v2(db, "INSERT INTO \(quote(name)) VALUES (\(placeholders))", -1, &statement, nil) == SQLITE_OK,
                let statement
            else { throw .unreadable(String(cString: sqlite3_errmsg(db))) }
            defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for row in body {
                for c in 0..<width {
                    let index = Int32(c + 1)
                    let value = c < row.count ? row[c] : .empty
                    switch value {
                    case .empty: sqlite3_bind_null(statement, index)
                    case .number(let d) where types[c] == "INTEGER": sqlite3_bind_int64(statement, index, Int64(d))
                    case .number(let d) where types[c] == "REAL": sqlite3_bind_double(statement, index, d)
                    default: sqlite3_bind_text(statement, index, display(value), -1, transient)
                    }
                }
                guard sqlite3_step(statement) == SQLITE_DONE else { throw .unreadable(String(cString: sqlite3_errmsg(db))) }
                sqlite3_reset(statement)
            }
        }
        try exec("COMMIT")
    }

    static func display(_ value: CellValue) -> String {
        switch value {
        case .empty: ""
        case .number(let n): CellValue.plainNumberText(n)
        case .text(let s): s
        case .bool(let b): b ? "TRUE" : "FALSE"
        case .error(let e): e.rawValue
        }
    }
}
