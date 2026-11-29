public import Foundation

/// iCalendar (RFC 5545) events and to-dos as a table, and a table back to iCalendar.
///
/// Reading unfolds lines, unescapes text, and writes dates as ISO 8601: `2026-01-05` for all-day dates,
/// `2026-01-05T09:00:00Z` in UTC, and `2026-01-05T09:00:00-05:00` when a TZID has an offset: from the time zone
/// macOS knows by that name, or else from the file's own VTIMEZONE rules (yearly BYMONTH/BYDAY rules and fixed
/// onsets). Recurrence rules are kept as their RRULE text.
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
        let all = lines(CSVCodec.decode(data))
        let zones = timeZones(all)
        for p in all {
            if p.name == "BEGIN", ["VEVENT", "VTODO"].contains(p.value.uppercased()) {
                current = [:]
                depth = 0
                continue
            }
            guard current != nil else { continue }
            if p.name == "BEGIN" { depth += 1; continue }  // VALARM and the like
            if p.name == "END", depth > 0 { depth -= 1; continue }
            if p.name == "END" {
                rows.append(row(current ?? [:], zones: zones))
                current = nil
                continue
            }
            if depth == 0, current?[p.name] == nil { current?[p.name] = p }
        }
        return Workbook(sheets: [TableSheet.sheet(id: 0, name: "Events", rows: rows)])
    }

    static func row(_ e: [String: Property], zones: [String: VTimeZone] = [:]) -> [String] {
        let start = e["DTSTART"], end = e["DTEND"] ?? e["DUE"]
        let allDay = start.map { $0.params["VALUE"] == "DATE" || !$0.value.contains("T") } ?? false
        let startText: String = start.map { date($0, zones: zones) } ?? ""
        let endText: String = end.map { date($0, zones: zones) } ?? ""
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
    static func date(_ p: Property, zones: [String: VTimeZone] = [:]) -> String {
        let v = p.value.trimmingCharacters(in: .whitespaces)
        let digits = Array(v)
        guard digits.count >= 8 else { return v }
        let day = "\(String(digits[0..<4]))-\(String(digits[4..<6]))-\(String(digits[6..<8]))"
        guard digits.count >= 15, digits[8] == "T" else { return day }
        let time = "\(String(digits[9..<11])):\(String(digits[11..<13])):\(String(digits[13..<15]))"
        if v.hasSuffix("Z") { return "\(day)T\(time)Z" }
        guard let id = p.params["TZID"] else { return "\(day)T\(time)" }
        let parts = [digits[0..<4], digits[4..<6], digits[6..<8], digits[9..<11], digits[11..<13], digits[13..<15]].map {
            Int(String($0)) ?? 0
        }
        let local = DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4], second: parts[5])
        let seconds: Int
        if let zone = TimeZone(identifier: id) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            guard let moment = calendar.date(from: local) else { return "\(day)T\(time)" }
            seconds = zone.secondsFromGMT(for: moment)
        } else if let rules = zones[id], let offset = rules.offset(at: local) {
            seconds = offset
        } else {
            return "\(day)T\(time)"
        }
        let offset = seconds / 60
        return "\(day)T\(time)" + String(format: "%@%02d:%02d", offset < 0 ? "-" : "+", abs(offset) / 60, abs(offset) % 60)
    }

    // MARK: VTIMEZONE

    /// One VTIMEZONE: its STANDARD and DAYLIGHT observances.
    struct VTimeZone {
        struct Observance {
            /// First onset, as wall-clock time in the offset before it.
            var start: DateComponents
            var offsetTo: Int
            /// Yearly rule: month and the nth (or, negative, nth-last) weekday (1 = Sunday).
            var month: Int?, ordinal: Int?, weekday: Int?
            var until: DateComponents?
        }
        var observances: [Observance] = []

        static let wallClock: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            return calendar
        }()

        /// The UTC offset in force at wall-clock time `local`, from the observance whose latest
        /// onset at or before it is the most recent.
        func offset(at local: DateComponents) -> Int? {
            let cal = Self.wallClock
            guard let moment = cal.date(from: local), let year = local.year else { return nil }
            var best: (onset: Date, offset: Int)?
            for observance in observances {
                guard let first = cal.date(from: observance.start) else { continue }
                var onsets = [first]
                if let month = observance.month, let ordinal = observance.ordinal, let weekday = observance.weekday {
                    let limit = observance.until.flatMap { cal.date(from: $0) }
                    for y in [year - 1, year] {
                        guard let monthStart = cal.date(from: DateComponents(year: y, month: month, day: 1)),
                            let days = cal.range(of: .day, in: .month, for: monthStart)?.count
                        else { continue }
                        // The nth weekday counted from the month's start, or from its end when negative.
                        let firstWeekday = cal.component(.weekday, from: monthStart)
                        let firstMatch = 1 + (weekday - firstWeekday + 7) % 7
                        let lastMatch = firstMatch + (days - firstMatch) / 7 * 7
                        let day = ordinal > 0 ? firstMatch + (ordinal - 1) * 7 : lastMatch + (ordinal + 1) * 7
                        guard day >= 1, day <= days else { continue }
                        let c = DateComponents(
                            year: y, month: month, day: day, hour: observance.start.hour, minute: observance.start.minute,
                            second: observance.start.second)
                        if let onset = cal.date(from: c), onset >= first, limit.map({ onset <= $0 }) ?? true { onsets.append(onset) }
                    }
                }
                for onset in onsets where onset <= moment && (best.map { onset > $0.onset } ?? true) {
                    best = (onset, observance.offsetTo)
                }
            }
            return best?.offset
        }
    }

    /// Every VTIMEZONE in the file by TZID.
    static func timeZones(_ properties: [Property]) -> [String: VTimeZone] {
        var zones: [String: VTimeZone] = [:]
        var id: String?, zone = VTimeZone(), current: [String: Property]?
        for p in properties {
            switch (p.name, p.value.uppercased()) {
            case ("BEGIN", "VTIMEZONE"): (id, zone) = (nil, VTimeZone())
            case ("END", "VTIMEZONE"): if let id { zones[id] = zone }
            case ("BEGIN", "STANDARD"), ("BEGIN", "DAYLIGHT"): current = [:]
            case ("END", "STANDARD"), ("END", "DAYLIGHT"):
                if let observance = current.flatMap(observance) { zone.observances.append(observance) }
                current = nil
            case ("TZID", _) where current == nil: id = p.value
            default: if current != nil, current?[p.name] == nil { current?[p.name] = p }
            }
        }
        return zones
    }

    static func observance(_ p: [String: Property]) -> VTimeZone.Observance? {
        guard let start = p["DTSTART"].flatMap({ components($0.value) }), let to = p["TZOFFSETTO"].flatMap({ utcOffset($0.value) })
        else { return nil }
        var observance = VTimeZone.Observance(start: start, offsetTo: to)
        if let rule = p["RRULE"]?.value {
            var parts: [String: String] = [:]
            for pair in rule.split(separator: ";") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { parts[kv[0].uppercased()] = kv[1] }
            }
            let days = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
            if parts["FREQ"]?.uppercased() == "YEARLY", let month = parts["BYMONTH"].flatMap({ Int($0) }),
                let byDay = parts["BYDAY"]?.uppercased(), byDay.count >= 2,
                let weekday = days.firstIndex(of: String(byDay.suffix(2)))
            {
                let count = byDay.dropLast(2)
                observance.month = month
                observance.weekday = weekday + 1
                // "SU" alone with a BYMONTHDAY range is rare; treat a bare day as the first.
                observance.ordinal = count.isEmpty ? 1 : Int(count.replacingOccurrences(of: "+", with: ""))
                observance.until = parts["UNTIL"].flatMap(components)
            }
        }
        return observance
    }

    /// `19701025T030000` (or with `Z`) → its parts.
    static func components(_ value: String) -> DateComponents? {
        let d = Array(value.trimmingCharacters(in: .whitespaces))
        guard d.count >= 8, let y = Int(String(d[0..<4])), let m = Int(String(d[4..<6])), let day = Int(String(d[6..<8])) else {
            return nil
        }
        var c = DateComponents(year: y, month: m, day: day, hour: 0, minute: 0, second: 0)
        if d.count >= 15, d[8] == "T" {
            c.hour = Int(String(d[9..<11]))
            c.minute = Int(String(d[11..<13]))
            c.second = Int(String(d[13..<15]))
        }
        return c
    }

    /// `-0500` / `+0530` / `+013045` → seconds east of UTC.
    static func utcOffset(_ value: String) -> Int? {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard let sign = v.first, sign == "+" || sign == "-" else { return nil }
        let d = Array(v.dropFirst())
        guard d.count == 4 || d.count == 6, let h = Int(String(d[0..<2])), let m = Int(String(d[2..<4])) else { return nil }
        let s = d.count == 6 ? Int(String(d[4..<6])) ?? 0 : 0
        return (sign == "-" ? -1 : 1) * (h * 3600 + m * 60 + s)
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
