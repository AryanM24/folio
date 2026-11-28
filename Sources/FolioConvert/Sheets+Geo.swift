import FolioCode
import FolioSheets
import Foundation

/// GPX, KML and GeoJSON as one table of points, and that table back to any of the three.
///
/// Every row is a point: a waypoint, a track point or a route point, with the track (or route) name and segment
/// it belongs to. Coordinates are copied as written, so a round trip keeps every digit.
nonisolated enum GeoTable {
    static let header = ["Type", "Name", "Latitude", "Longitude", "Elevation", "Time", "Track", "Segment", "Description"]

    struct Point {
        var type = "waypoint"
        var name = "", lat = "", lon = "", ele = "", time = "", track = "", segment = "", description = ""
        var row: [String] {
            [
                TableSheet.text(type), TableSheet.text(name), lat, lon, ele, TableSheet.text(time), TableSheet.text(track), segment,
                TableSheet.text(description),
            ]
        }
    }

    static func workbook(_ points: [Point]) -> Workbook {
        Workbook(sheets: [TableSheet.sheet(id: 0, name: "Points", rows: [header.map(TableSheet.text)] + points.map(\.row))])
    }

    /// Only a number goes into a coordinate cell; anything else would break the output file.
    static func number(_ s: String?) -> String {
        let t = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Double also parses "nan", "inf" and hex floats, which GPX, KML and GeoJSON can't carry.
        guard let value = Double(t), value.isFinite, !t.lowercased().contains("x") else { return "" }
        return t
    }

    // MARK: Reading

    static func children(_ e: XMLElement, _ name: String) -> [XMLElement] {
        (e.children ?? []).compactMap { $0 as? XMLElement }.filter { ($0.localName ?? $0.name) == name }
    }

    static func child(_ e: XMLElement, _ name: String) -> String {
        children(e, name).first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func document(_ data: Data, _ format: Format) throws -> XMLElement {
        // No external entities: the parser only ever sees this file.
        guard let doc = try? XMLDocument(data: data, options: [.nodePreserveCDATA, .nodeLoadExternalEntitiesNever]),
            let root = doc.rootElement()
        else {
            throw ConvertError(.corruptInput, "This isn't a readable \(format.title) file.")
        }
        return root
    }

    static func gpx(_ data: Data) throws -> [Point] {
        let root = try document(data, .gpx)
        var points: [Point] = []
        func point(_ e: XMLElement, _ type: String, track: String = "", segment: Int = 0) -> Point {
            Point(
                type: type, name: child(e, "name"), lat: number(e.attribute(forName: "lat")?.stringValue),
                lon: number(e.attribute(forName: "lon")?.stringValue), ele: number(child(e, "ele")), time: child(e, "time"), track: track,
                segment: type == "trackpoint" ? String(segment) : "", description: child(e, "desc"))
        }
        for w in children(root, "wpt") { points.append(point(w, "waypoint")) }
        for (i, r) in children(root, "rte").enumerated() {
            let name = child(r, "name").isEmpty ? "Route \(i + 1)" : child(r, "name")
            for p in children(r, "rtept") { points.append(point(p, "routepoint", track: name)) }
        }
        for (i, t) in children(root, "trk").enumerated() {
            let name = child(t, "name").isEmpty ? "Track \(i + 1)" : child(t, "name")
            for (s, seg) in children(t, "trkseg").enumerated() {
                for p in children(seg, "trkpt") { points.append(point(p, "trackpoint", track: name, segment: s + 1)) }
            }
        }
        return points
    }

    static func kml(_ data: Data) throws -> [Point] {
        let root = try document(data, .kml)
        var points: [Point] = []
        var lines = 0
        func coordinates(_ text: String) -> [[String]] {
            text.split(whereSeparator: \.isWhitespace).map { $0.split(separator: ",").map(String.init) }.filter { $0.count >= 2 }
        }
        func walk(_ e: XMLElement, placemark: (name: String, description: String)?) {
            let tag = e.localName ?? e.name ?? ""
            var placemark = placemark
            if tag == "Placemark" { placemark = (child(e, "name"), child(e, "description")) }
            if let pm = placemark {
                switch tag {
                case "Point":
                    for c in coordinates(child(e, "coordinates")) {
                        points.append(
                            Point(
                                name: pm.name, lat: number(c[1]), lon: number(c[0]), ele: number(c.count > 2 ? c[2] : ""),
                                description: pm.description))
                    }
                    return
                case "LineString", "LinearRing":
                    lines += 1
                    let name = pm.name.isEmpty ? "Track \(lines)" : pm.name
                    for c in coordinates(child(e, "coordinates")) {
                        points.append(
                            Point(
                                type: "trackpoint", lat: number(c[1]), lon: number(c[0]), ele: number(c.count > 2 ? c[2] : ""), track: name,
                                segment: "1",
                                description: pm.description))
                    }
                    return
                default: break
                }
            }
            for c in (e.children ?? []).compactMap({ $0 as? XMLElement }) { walk(c, placemark: placemark) }
        }
        walk(root, placemark: nil)
        return points
    }

    static func geojson(_ data: Data) throws -> [Point] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ConvertError(.corruptInput, "This isn't a readable GeoJSON file.")
        }
        var points: [Point] = []
        var lines = 0
        func text(_ any: Any?) -> String {
            switch any {
            case let s as String: s
            case let n as NSNumber: n.stringValue
            default: ""
            }
        }
        func point(_ c: Any, base: Point, time: String = "") -> Point? {
            guard let c = c as? [Any], c.count >= 2 else { return nil }
            var p = base
            p.lon = number(text(c[0]))
            p.lat = number(text(c[1]))
            p.ele = c.count > 2 ? number(text(c[2])) : ""
            if !time.isEmpty { p.time = time }
            return p
        }
        func line(_ coords: Any?, base: Point, segment: Int, times: [Any]) {
            for (i, c) in ((coords as? [Any]) ?? []).enumerated() {
                var b = base
                b.type = "trackpoint"
                b.segment = String(segment)
                if let p = point(c, base: b, time: i < times.count ? text(times[i]) : "") { points.append(p) }
            }
        }
        func geometry(_ g: [String: Any]?, properties: [String: Any]) {
            guard let g else { return }
            var base = Point(
                name: text(properties["name"] ?? properties["title"]), time: text(properties["time"]),
                description: text(properties["description"] ?? properties["desc"]))
            let times = (properties["coordTimes"] as? [Any]) ?? (properties["times"] as? [Any]) ?? []
            switch g["type"] as? String {
            case "Point":
                if let p = g["coordinates"].flatMap({ point($0, base: base) }) { points.append(p) }
            case "MultiPoint":
                for c in (g["coordinates"] as? [Any]) ?? [] { if let p = point(c, base: base) { points.append(p) } }
            case "LineString":
                lines += 1
                base.track = base.name.isEmpty ? "Track \(lines)" : base.name
                base.name = ""
                line(g["coordinates"], base: base, segment: 1, times: times)
            case "MultiLineString", "Polygon":
                lines += 1
                base.track = base.name.isEmpty ? "Track \(lines)" : base.name
                base.name = ""
                for (s, part) in ((g["coordinates"] as? [Any]) ?? []).enumerated() {
                    line(part, base: base, segment: s + 1, times: (s < times.count ? times[s] as? [Any] : nil) ?? [])
                }
            case "GeometryCollection":
                for sub in (g["geometries"] as? [[String: Any]]) ?? [] { geometry(sub, properties: properties) }
            default: break
            }
        }
        switch root["type"] as? String {
        case "FeatureCollection":
            for f in (root["features"] as? [[String: Any]]) ?? [] {
                geometry(f["geometry"] as? [String: Any], properties: (f["properties"] as? [String: Any]) ?? [:])
            }
        case "Feature": geometry(root["geometry"] as? [String: Any], properties: (root["properties"] as? [String: Any]) ?? [:])
        default: geometry(root, properties: [:])
        }
        return points
    }

    // MARK: Writing

    /// Points from table rows whose first row names the columns (Latitude/lat, Longitude/lon/lng, Elevation/ele,
    /// Time, Name, Type, Track, Segment, Description). Rows without both coordinates are left out.
    static func points(_ rows: [[String]]) throws -> [Point] {
        let header = (rows.first ?? []).map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        func column(_ names: String...) -> Int? { header.firstIndex { names.contains($0) } }
        guard let lat = column("latitude", "lat", "y"), let lon = column("longitude", "lon", "lng", "long", "x") else {
            throw ConvertError(.unsupportedInput, "There's no Latitude and Longitude column.", hint: "Name the columns lat and lon.")
        }
        let ele = column("elevation", "ele", "altitude", "alt"), time = column("time", "timestamp", "date")
        let name = column("name", "title"), type = column("type", "kind"), track = column("track", "route")
        let segment = column("segment"), desc = column("description", "desc", "notes")
        return rows.dropFirst().compactMap { row in
            func v(_ c: Int?) -> String { c.flatMap { $0 < row.count ? row[$0] : nil }?.trimmingCharacters(in: .whitespaces) ?? "" }
            let p = Point(
                type: ["trackpoint", "routepoint"].contains(v(type).lowercased()) ? v(type).lowercased() : "waypoint", name: v(name),
                lat: number(v(lat)), lon: number(v(lon)), ele: number(v(ele)), time: v(time), track: v(track), segment: v(segment),
                description: v(desc))
            return p.lat.isEmpty || p.lon.isEmpty ? nil : p
        }
    }

    /// Track (or route) points grouped by name, then segment, in first-seen order.
    static func groups(_ points: [Point], type: String) -> [(name: String, segments: [[Point]])] {
        var order: [String] = []
        var byName: [String: [(String, [Point])]] = [:]
        for p in points where p.type == type {
            if byName[p.track] == nil { order.append(p.track); byName[p.track] = [] }
            if let i = byName[p.track]!.firstIndex(where: { $0.0 == p.segment }) {
                byName[p.track]![i].1.append(p)
            } else {
                byName[p.track]!.append((p.segment, [p]))
            }
        }
        return order.map { ($0, byName[$0]!.map(\.1)) }
    }

    static func xml(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(
            of: ">", with: "&gt;"
        )
        .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func gpx(_ points: [Point]) -> String {
        var out = """
            <?xml version="1.0" encoding="UTF-8"?>
            <gpx version="1.1" creator="Folio" xmlns="http://www.topografix.com/GPX/1/1">

            """
        func body(_ p: Point, _ tag: String, _ indent: String) -> String {
            var s = "\(indent)<\(tag) lat=\"\(p.lat)\" lon=\"\(p.lon)\">"
            if !p.ele.isEmpty { s += "<ele>\(p.ele)</ele>" }
            if !p.time.isEmpty { s += "<time>\(xml(p.time))</time>" }
            if !p.name.isEmpty { s += "<name>\(xml(p.name))</name>" }
            if !p.description.isEmpty { s += "<desc>\(xml(p.description))</desc>" }
            return s + "</\(tag)>\n"
        }
        for p in points where p.type == "waypoint" { out += body(p, "wpt", "  ") }
        for route in groups(points, type: "routepoint") {
            out += "  <rte>" + (route.name.isEmpty ? "" : "<name>\(xml(route.name))</name>") + "\n"
            for p in route.segments.joined() { out += body(p, "rtept", "    ") }
            out += "  </rte>\n"
        }
        for track in groups(points, type: "trackpoint") {
            out += "  <trk>" + (track.name.isEmpty ? "" : "<name>\(xml(track.name))</name>") + "\n"
            for segment in track.segments {
                out += "    <trkseg>\n"
                for p in segment { out += body(p, "trkpt", "      ") }
                out += "    </trkseg>\n"
            }
            out += "  </trk>\n"
        }
        return out + "</gpx>\n"
    }

    static func kml(_ points: [Point]) -> String {
        func coord(_ p: Point) -> String { "\(p.lon),\(p.lat)" + (p.ele.isEmpty ? "" : ",\(p.ele)") }
        var out = """
            <?xml version="1.0" encoding="UTF-8"?>
            <kml xmlns="http://www.opengis.net/kml/2.2"><Document>

            """
        for p in points where p.type == "waypoint" {
            out += "<Placemark><name>\(xml(p.name))</name>"
            if !p.description.isEmpty { out += "<description>\(xml(p.description))</description>" }
            out += "<Point><coordinates>\(coord(p))</coordinates></Point></Placemark>\n"
        }
        for type in ["routepoint", "trackpoint"] {
            for track in groups(points, type: type) {
                out += "<Placemark><name>\(xml(track.name))</name><MultiGeometry>"
                for segment in track.segments {
                    out += "<LineString><coordinates>" + segment.map(coord).joined(separator: " ") + "</coordinates></LineString>"
                }
                out += "</MultiGeometry></Placemark>\n"
            }
        }
        return out + "</Document></kml>\n"
    }

    static func geojson(_ points: [Point]) -> String {
        let q = JSONSheet.quote
        func coord(_ p: Point) -> String { "[\(p.lon),\(p.lat)" + (p.ele.isEmpty ? "" : ",\(p.ele)") + "]" }
        var features: [String] = []
        for p in points where p.type == "waypoint" {
            var props = ["\"name\":\(q(p.name))"]
            if !p.time.isEmpty { props.append("\"time\":\(q(p.time))") }
            if !p.description.isEmpty { props.append("\"description\":\(q(p.description))") }
            features.append(
                "{\"type\":\"Feature\",\"properties\":{\(props.joined(separator: ","))},\"geometry\":{\"type\":\"Point\",\"coordinates\":\(coord(p))}}"
            )
        }
        for type in ["routepoint", "trackpoint"] {
            for track in groups(points, type: type) {
                let lines = track.segments.map { "[" + $0.map(coord).joined(separator: ",") + "]" }
                var props = ["\"name\":\(q(track.name))", "\"type\":\(q(type == "trackpoint" ? "track" : "route"))"]
                if track.segments.joined().contains(where: { !$0.time.isEmpty }) {
                    let times = track.segments.map { "[" + $0.map { q($0.time) }.joined(separator: ",") + "]" }
                    props.append("\"coordTimes\":" + (times.count == 1 ? times[0] : "[" + times.joined(separator: ",") + "]"))
                }
                let geometry =
                    lines.count == 1
                    ? "{\"type\":\"LineString\",\"coordinates\":\(lines[0])}"
                    : "{\"type\":\"MultiLineString\",\"coordinates\":[\(lines.joined(separator: ","))]}"
                features.append("{\"type\":\"Feature\",\"properties\":{\(props.joined(separator: ","))},\"geometry\":\(geometry)}")
            }
        }
        let minified = "{\"type\":\"FeatureCollection\",\"features\":[" + features.joined(separator: ",") + "]}"
        return ((try? JSONTools.format(minified)) ?? minified) + "\n"
    }
}
