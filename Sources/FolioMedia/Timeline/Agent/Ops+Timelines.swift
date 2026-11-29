import FolioKit
import Foundation

/// Several timelines in one project, and the order of tracks.
nonisolated extension VideoOps {
    static let timelineOps: [String: OpHandler] = [
        "timeline": OpHandler(keys: ["action", "timeline", "name", "from"]) { a, p, _ in
            let action = try a.string("action") ?? "list"
            func target(_ key: String) throws -> TimelineID {
                guard let text = try a.string(key) else { throw a.fail("“\(key)” is required: a timeline's id or name.") }
                guard let id = p.timeline(matching: text) else {
                    throw a.fail("No timeline “\(text)”. Timelines: \(p.timelines.map(\.name).joined(separator: ", ")).")
                }
                return id
            }
            switch action {
            case "list": break
            case "create", "new":
                _ = try p.addTimeline(name: try a.string("name"))
            case "duplicate":
                _ = try p.addTimeline(name: try a.string("name"), from: a.has("from") ? try target("from") : p.activeTimelineID)
            case "switch":
                try p.switchTimeline(to: try target("timeline"))
            case "rename":
                try p.renameTimeline(a.has("timeline") ? try target("timeline") : p.activeTimelineID, to: try a.requiredString("name"))
            case "delete":
                try p.deleteTimeline(try target("timeline"))
            default:
                throw a.fail("“action” is list, create, duplicate, switch, rename or delete.")
            }
            return [
                "active": p.activeTimelineID.description, "name": p.activeTimelineName,
                "timelines": p.timelines.map {
                    ["id": $0.id.description, "name": $0.name, "active": $0.isActive, "duration_s": $0.duration.json, "clips": $0.clips]
                        as [String: Any]
                },
            ]
        },
        "move_track": OpHandler(keys: ["track", "to"]) { a, p, _ in
            let id = try trackID(a.values["track"], in: p)
            try p.moveTrack(id, to: Int(try a.requiredDouble("to")))
            return ["tracks": p.tracks.map(\.name)]
        },
    ]
}
