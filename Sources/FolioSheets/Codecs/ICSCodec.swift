public import Foundation

/// iCalendar (RFC 5545) events and to-dos as a table, and a table back to iCalendar.
///
/// Reading unfolds lines, unescapes text, and writes dates as ISO 8601: `2026-01-05` for all-day dates,
/// `2026-01-05T09:00:00Z` in UTC, and `2026-01-05T09:00:00-05:00` when a TZID names a time zone macOS knows.
/// Recurrence rules are kept as their RRULE text; VTIMEZONE rules aren't applied.
public nonisolated enum ICSCodec {
    public static let header = [
        "Summary", "Start", "End", "All day", "Time zone", "Location", "Description", "Recurrence", "Status", "UID",
    ]

    struct Property {
        var name: String
        var params: [String: String]
        var value: String
    }

    /// The content lines, unfolded (a line starting with a space or tab continues the one before).
    static func lines(_ text: String) -> [Property] {
        var unfolded: [String] = []
        for raw in text.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }) {
            if let first = raw.first, first == " " || first == "\t", !unfolded.isEmpty {
                unfolded[unfolded.count - 1] += raw.dropFirst()
            } else {
                unfolded.append(String(raw))
            }
        }
        return unfolded.compactMap { line in
            // The value starts at the first colon outside a quoted parameter.
            var quoted = false
            guard
                let colon = line.firstIndex(where: { ch in
                    if ch == "\"" { quoted.toggle() }
                    return ch == ":" && !quoted
                })
            else { return nil }
            let head = line[..<colon].split(separator: ";", omittingEmptySubsequences: false)
            var params: [String: String] = [:]
            for p in head.dropFirst() {
                let kv = p.split(separator: "=", maxSplits: 1)
                if kv.count == 2 { params[kv[0].uppercased()] = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            }
            return Property(
                name: head.first.map { $0.uppercased() } ?? "", params: params, value: String(line[line.index(after: colon)...]))
        }
    }

    public static func read(_ data: Data) -> Workbook {
        var rows = [header.map(TableSheet.text)]
        var current: [String: Property]?
        var depth = 0
        for p in lines(CSVCodec.decode(data)) {
            if p.name == "BEGIN", ["VEVENT", "VTODO"].contains(p.value.uppercased()) {
                current = [:]
                depth = 0
                continue
            }
            guard current != nil else { continue }
            if p.name == "BEGIN" { depth += 1; continue }  // VALARM and the like
            if p.name == "END", depth > 0 { depth -= 1; continue }
            if p.name == "END" {
                rows.append(row(current ?? [:]))
                current = nil
                continue
            }
            if depth == 0, current?[p.name] == nil { current?[p.name] = p }
        }
        return Workbook(sheets: [TableSheet.sheet(id: 0, name: "Events", rows: rows)])
    }

    static func row(_ e: [String: Property]) -> [String] {
        let start = e["DTSTART"], end = e["DTEND"] ?? e["DUE"]
        let allDay = start.map { $0.params["VALUE"] == "DATE" || !$0.value.contains("T") } ?? false
        let startText: String = start.map(date) ?? ""
        let endText: String = end.map(date) ?? ""
        let zone: String = start?.params["TZID"] ?? ""
        var texts: [String] = [unescape(e["SUMMARY"]?.value), startText, endText]
        texts += [zone, unescape(e["LOCATION"]?.value), unescape(e["DESCRIPTION"]?.value)]
        texts += [e["RRULE"]?.value ?? "", e["STATUS"]?.value ?? "", e["UID"]?.value ?? ""]
        var row = texts.map(TableSheet.text)
        row.insert(allDay ? "TRUE" : "FALSE", at: 3)
        return row
    }

    static func unescape(_ s: String?) -> String {
        guard let s else { return "" }
        var out = "", escaped = false
        for ch in s {
            if escaped {
                out.append(ch == "n" || ch == "N" ? "\n" : ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                out.append(ch)
            }
        }
        return out
    }

    /// `20260105` → `2026-01-05`; `20260105T090000Z` → `2026-01-05T09:00:00Z`; with a known TZID, its UTC offset.
    static func date(_ p: Property) -> String {
        let v = p.value.trimmingCharacters(in: .whitespaces)
        let digits = Array(v)
        guard digits.count >= 8 else { return v }
        let day = "\(String(digits[0..<4]))-\(String(digits[4..<6]))-\(String(digits[6..<8]))"
        guard digits.count >= 15, digits[8] == "T" else { return day }
        let time = "\(String(digits[9..<11])):\(String(digits[11..<13])):\(String(digits[13..<15]))"
        if v.hasSuffix("Z") { return "\(day)T\(time)Z" }
        guard let id = p.params["TZID"], let zone = TimeZone(identifier: id) else { return "\(day)T\(time)" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = [digits[0..<4], digits[4..<6], digits[6..<8], digits[9..<11], digits[11..<13], digits[13..<15]].map {
            Int(String($0)) ?? 0
        }
        guard
            let moment = calendar.date(
                from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4], second: parts[5]))
        else {
            return "\(day)T\(time)"
        }
        let offset = zone.secondsFromGMT(for: moment) / 60
        return "\(day)T\(time)" + String(format: "%@%02d:%02d", offset < 0 ? "-" : "+", abs(offset) / 60, abs(offset) % 60)
    }

    // MARK: Writing

    /// A VCALENDAR from rows whose first row names the columns (Summary/Title, Start, End, Location, Description,
    /// Recurrence, UID, All day). Start accepts `2026-01-05`, `2026-01-05 09:00`, ISO 8601 with Z or an offset.
    public static func write(_ rows: [[String]]) -> Data {
        let header = (rows.first ?? []).map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        func column(_ names: String...) -> Int? { header.firstIndex { names.contains($0) } }
        let summary = column("summary", "title", "subject", "name", "event")
        let start = column("start", "dtstart", "date", "start date", "begin")
        let end = column("end", "dtend", "end date", "due")
        let location = column("location", "place", "where")
        let description = column("description", "notes", "note", "details")
        let rrule = column("recurrence", "rrule")
        let uid = column("uid", "id")
        let allDay = column("all day", "allday", "all-day")
        let stamp = stampFormatter.string(from: Date())

        var out = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Folio//Folio//EN", "CALSCALE:GREGORIAN"]
        for (i, row) in rows.dropFirst().enumerated() {
            func value(_ c: Int?) -> String { c.flatMap { $0 < row.count ? row[$0] : nil }?.trimmingCharacters(in: .whitespaces) ?? "" }
            guard !row.allSatisfy(\.isEmpty) else { continue }
            out.append("BEGIN:VEVENT")
            out.append("UID:" + (value(uid).isEmpty ? "folio-\(i + 1)-\(stamp)@folio.app" : escape(value(uid))))
            out.append("DTSTAMP:" + stamp)
            let whole = ["true", "yes", "1"].contains(value(allDay).lowercased())
            if let s = icsDate(value(start), allDay: whole) { out.append("DTSTART" + s) }
            if let e = icsDate(value(end), allDay: whole) { out.append("DTEND" + e) }
            if !value(summary).isEmpty { out.append("SUMMARY:" + escape(value(summary))) }
            if !value(location).isEmpty { out.append("LOCATION:" + escape(value(location))) }
            if !value(description).isEmpty { out.append("DESCRIPTION:" + escape(value(description))) }
            // Unescaped, so line breaks go: a cell must not be able to start a property of its own.
            let rule = value(rrule).components(separatedBy: .newlines).joined().replacingOccurrences(of: "RRULE:", with: "")
            if !rule.isEmpty { out.append("RRULE:" + rule) }
            out.append("END:VEVENT")
        }
        out.append("END:VCALENDAR")
        return Data((out.flatMap(fold).joined(separator: "\r\n") + "\r\n").utf8)
    }

    static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f
    }()

    /// `;VALUE=DATE:20260105`, `:20260105T090000Z` or `:20260105T090000` (floating), from what a sheet holds.
    static func icsDate(_ s: String, allDay: Bool) -> String? {
        guard !s.isEmpty else { return nil }
        let digits = s.filter(\.isNumber)
        guard digits.count >= 8 else { return nil }
        if allDay || digits.count < 12 { return ";VALUE=DATE:" + digits.prefix(8) }
        let time = String(digits.dropFirst(8).prefix(6)).padding(toLength: 6, withPad: "0", startingAt: 0)
        // An explicit offset or Z becomes UTC.
        if let moment = ISO8601DateFormatter().date(from: s.replacingOccurrences(of: " ", with: "T")),
            s.hasSuffix("Z") || s.dropFirst(10).contains(where: { $0 == "+" || $0 == "-" })
        {
            return ":" + stampFormatter.string(from: moment)
        }
        return ":" + digits.prefix(8) + "T" + time
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;").replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(
                of: "\r", with: "\\n")
    }

    /// Lines longer than 75 octets continue on the next line after a space (never splitting a character).
    static func fold(_ line: String) -> [String] {
        var lines: [String] = [], current = "", size = 0
        for ch in line {
            let n = String(ch).utf8.count
            if size + n > (lines.isEmpty ? 75 : 74) {
                lines.append(lines.isEmpty ? current : " " + current)
                current = ""
                size = 0
            }
            current.append(ch)
            size += n
        }
        lines.append(lines.isEmpty ? current : " " + current)
        return lines
    }
}
