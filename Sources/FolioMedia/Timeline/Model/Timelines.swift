import Foundation

nonisolated enum TimelineTag {}
typealias TimelineID = Identifier<TimelineTag>

nonisolated extension TimelineID {
    /// The timeline every project starts with, until it is given another.
    static let main = TimelineID(UUID(uuidString: "00000000-0000-0000-0000-00000000F011")!)
}

/// A timeline that isn't the one being edited. Sources and transcripts are shared by the
/// whole project; everything else a timeline is lives here.
nonisolated struct SavedTimeline: Codable, Equatable, Sendable, Identifiable {
    var id = TimelineID()
    var name: String
    var settings: ProjectSettings
    var tracks: [Track]
    var markers: [Marker] = []
    var captions: [CaptionTrack] = []
    var multicams: [MulticamGroup]?

    /// A copy whose clips, tracks, markers and groups are all new, so ids stay unique.
    func duplicated(name: String) -> SavedTimeline {
        var copy = self
        copy.id = TimelineID()
        copy.name = name
        var regroup = Regroup()
        var trackMap: [TrackID: TrackID] = [:]
        var groupMap: [MulticamID: MulticamID] = [:]
        for g in copy.multicams ?? [] { groupMap[g.id] = MulticamID() }
        for t in copy.tracks.indices {
            let fresh = TrackID()
            trackMap[copy.tracks[t].id] = fresh
            copy.tracks[t].id = fresh
            for c in copy.tracks[t].clips.indices {
                copy.tracks[t].clips[c].id = ClipID()
                copy.tracks[t].clips[c].groupID = regroup[copy.tracks[t].clips[c].groupID]
                if let stamp = copy.tracks[t].clips[c].multicam {
                    copy.tracks[t].clips[c].multicam = MulticamStamp(group: groupMap[stamp.group] ?? stamp.group, angle: stamp.angle)
                }
            }
        }
        for m in copy.markers.indices { copy.markers[m].id = MarkerID() }
        copy.multicams = copy.multicams?.map { group in
            var g = group
            g.id = groupMap[group.id] ?? group.id
            g.program = trackMap[group.program] ?? group.program
            g.members = group.members.map { member in
                var m = member
                m.track = member.track.flatMap { trackMap[$0] }
                return m
            }
            return g
        }
        return copy
    }
}

nonisolated struct TimelineInfo: Equatable, Sendable {
    var id: TimelineID
    var name: String
    var isActive: Bool
    var duration: Time
    var clips: Int
}

nonisolated extension Project {
    var activeTimelineID: TimelineID { timelineID ?? .main }
    var activeTimelineName: String { timelineName ?? "Timeline 1" }

    private func saved() -> SavedTimeline {
        var t = SavedTimeline(id: activeTimelineID, name: activeTimelineName, settings: settings, tracks: tracks)
        t.markers = markers
        t.captions = captions
        t.multicams = multicams
        return t
    }

    /// Every timeline in its stable order, the active one's content included.
    private var allTimelines: [SavedTimeline] {
        var all = otherTimelines ?? []
        all.insert(saved(), at: min(timelineSlot ?? 0, all.count))
        return all
    }

    private mutating func setAll(_ all: [SavedTimeline], active: Int) {
        let t = all[active]
        timelineID = t.id
        timelineName = t.name
        settings = t.settings
        tracks = t.tracks
        markers = t.markers
        captions = t.captions
        multicams = t.multicams
        var others = all
        others.remove(at: active)
        otherTimelines = others.isEmpty ? nil : others
        timelineSlot = active == 0 ? nil : active
    }

    var timelines: [TimelineInfo] {
        allTimelines.map {
            TimelineInfo(
                id: $0.id, name: $0.name, isActive: $0.id == activeTimelineID, duration: $0.tracks.map(\.end).max() ?? .zero,
                clips: $0.tracks.map(\.clips.count).reduce(0, +))
        }
    }

    /// A timeline by id or (case-insensitive) name.
    func timeline(matching text: String) -> TimelineID? {
        if let uuid = UUID(uuidString: text), timelines.contains(where: { $0.id.raw == uuid }) { return TimelineID(uuid) }
        return timelines.first { $0.name.caseInsensitiveCompare(text) == .orderedSame }?.id
    }

    private func uniqueName(_ wanted: String?, fallback: String) -> String {
        let base = (wanted?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        let taken = Set(timelines.map { $0.name.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    /// Makes a timeline and switches to it. Without `from` it is empty (same canvas and
    /// frame rate as the current one); with `from` it is a full copy, the way to keep a
    /// version: copy, then edit the copy.
    @discardableResult
    mutating func addTimeline(name: String? = nil, from: TimelineID? = nil) throws -> TimelineID {
        var all = allTimelines
        let new: SavedTimeline
        if let from {
            guard let original = all.first(where: { $0.id == from }) else { throw EditError.invalid("No such timeline.") }
            new = original.duplicated(name: uniqueName(name, fallback: "\(original.name) copy"))
        } else {
            new = SavedTimeline(
                name: uniqueName(name, fallback: "Timeline \(all.count + 1)"), settings: settings,
                tracks: Project(settings: settings).tracks)
        }
        all.append(new)
        setAll(all, active: all.count - 1)
        return new.id
    }

    mutating func switchTimeline(to id: TimelineID) throws {
        guard id != activeTimelineID else { return }
        let all = allTimelines
        guard let i = all.firstIndex(where: { $0.id == id }) else { throw EditError.invalid("No such timeline.") }
        setAll(all, active: i)
    }

    mutating func renameTimeline(_ id: TimelineID, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw EditError.invalid("A timeline needs a name.") }
        if timelines.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            throw EditError.invalid("There's already a timeline called “\(name)”.")
        }
        var all = allTimelines
        guard let i = all.firstIndex(where: { $0.id == id }) else { throw EditError.invalid("No such timeline.") }
        all[i].name = name
        setAll(all, active: all.firstIndex { $0.id == activeTimelineID } ?? 0)
    }

    /// Deletes a timeline; deleting the active one switches to its neighbour. The last one stays.
    mutating func deleteTimeline(_ id: TimelineID) throws {
        var all = allTimelines
        guard all.count > 1 else { throw EditError.invalid("The last timeline can't be deleted.") }
        guard let i = all.firstIndex(where: { $0.id == id }) else { throw EditError.invalid("No such timeline.") }
        let active = all.firstIndex { $0.id == activeTimelineID } ?? 0
        all.remove(at: i)
        setAll(all, active: i == active ? min(i, all.count - 1) : (i < active ? active - 1 : active))
    }
}
