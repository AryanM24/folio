import FolioKit
import Foundation

/// Range markers, and changing or removing a marker after the fact (`marker` adds one).
nonisolated extension VideoOps {
    /// A marker by id, name or index in time order.
    static func markerRef(_ value: Any?, in p: Project) throws -> MarkerID {
        switch value {
        case let s as String:
            if let uuid = UUID(uuidString: s), let m = p.markers.first(where: { $0.id.raw == uuid }) { return m.id }
            if let m = p.markers.first(where: { $0.name.caseInsensitiveCompare(s) == .orderedSame }) { return m.id }
            throw FolioError("No marker “\(s)”.")
        case let n as NSNumber where !isBool(value):
            guard p.markers.indices.contains(n.intValue) else { throw FolioError("No marker \(n.intValue); there are \(p.markers.count).") }
            return p.markers[n.intValue].id
        default: throw FolioError("A marker is its id, name or index.")
        }
    }

    static let markerOps: [String: OpHandler] = [
        "update_marker": OpHandler(keys: ["marker", "at", "name", "kind", "duration", "note", "color", "done"]) { a, p, _ in
            let id = try markerRef(a.values["marker"], in: p)
            guard let i = p.markers.firstIndex(where: { $0.id == id }) else { throw a.fail("No such marker.") }
            if let t = try a.time("at") { p.markers[i].time = p.snap(t) }
            if let name = try a.string("name") { p.markers[i].name = name }
            if let kind = try a.choice("kind", Marker.Kind.self) { p.markers[i].kind = kind }
            if let done = try a.bool("done") { p.markers[i].isDone = done }
            try setMarkerDetails(a, id: id, in: &p)
            p.sortMarkers()
            return ["marker": id.description]
        },
        "remove_marker": OpHandler(keys: ["marker"]) { a, p, _ in
            let id = try markerRef(a.values["marker"], in: p)
            p.removeMarkers([id])
            return [:]
        },
    ]
}
