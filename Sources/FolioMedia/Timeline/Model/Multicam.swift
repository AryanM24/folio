import Foundation

nonisolated enum MulticamTag {}
typealias MulticamID = Identifier<MulticamTag>

/// Marks a clip as part of a multicam group: `angle` is the label of the camera (program
/// clips) or microphone (sound clips) it plays.
nonisolated struct MulticamStamp: Codable, Equatable, Sendable {
    var group: MulticamID
    var angle: String
}

/// Several recordings of one event, aligned on one clock. The clips are ordinary clips on
/// ordinary tracks (one program video track, one sound track per microphone), stamped with
/// the group, so every edit works on them; the group only remembers how the recordings line
/// up, so an angle can be switched for any stretch (`switchAngle`).
nonisolated struct MulticamGroup: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        /// A camera: its picture can be cut to; its own sound is not played.
        case angle
        /// A microphone: its sound is played on a track of its own.
        case mic
        /// A camera whose sound is played too.
        case both
    }

    struct Member: Codable, Equatable, Sendable {
        var label: String
        var source: SourceID
        var kind: Kind
        /// Group time at which the file's own time zero plays (can be negative).
        var offset: Time
        /// 0…1 when the offset came from matching sound.
        var confidence: Double?
        /// `timecode`, `audio`, `pinned` or `master`.
        var method: String?
        /// The sound track, for members that play sound.
        var track: TrackID?

        var hasPicture: Bool { kind != .mic }
        var hasSound: Bool { kind != .angle }
    }

    var id = MulticamID()
    var name: String
    var members: [Member]
    /// Label of the member whose clock is the group's.
    var master: String
    /// The video track the cut lives on.
    var program: TrackID
    /// Timeline time of group time zero.
    var origin: Time

    func member(_ label: String) -> Member? { members.first { $0.label.caseInsensitiveCompare(label) == .orderedSame } }
}

/// One member as a caller describes it, before the group exists.
nonisolated struct MulticamInput: Sendable {
    var source: MediaSource
    var label: String
    var kind: MulticamGroup.Kind
    /// Group time of the file's time zero, already worked out.
    var offset: Time
    var confidence: Double?
    var method: String?
}

nonisolated extension Project {
    func multicam(_ id: MulticamID) -> MulticamGroup? { multicams?.first { $0.id == id } }

    /// The group a clip belongs to.
    func multicam(of clip: ClipID) -> MulticamGroup? { self.clip(clip)?.multicam.flatMap { multicam($0.group) } }

    /// Lays a group out: the first camera on a new program track, a sound track per
    /// microphone. The group's earliest moment lands at `start`.
    @discardableResult
    mutating func createMulticam(name: String, members: [MulticamInput], master: String, at start: Time) throws -> MulticamID {
        guard members.count >= 2 else { throw EditError.invalid("A multicam group needs at least two recordings.") }
        guard Set(members.map { $0.label.lowercased() }).count == members.count else {
            throw EditError.invalid("Each angle needs its own label.")
        }
        guard members.contains(where: { $0.kind != .mic }) else { throw EditError.invalid("A multicam group needs at least one camera.") }
        guard members.contains(where: { $0.label.caseInsensitiveCompare(master) == .orderedSame }) else {
            throw EditError.invalid("The master “\(master)” isn't one of the members.")
        }
        let earliest = members.map(\.offset).min() ?? .zero
        let origin = snap(start) - snap(earliest)
        var group = MulticamGroup(name: name, members: [], master: master, program: TrackID(), origin: origin)
        let programTrack = addTrack(.video, name: uniqueTrackName("\(name) program"))
        group.program = programTrack
        var firstCamera = true
        for input in members {
            var member = MulticamGroup.Member(
                label: input.label, source: input.source.id, kind: input.kind, offset: snap(input.offset),
                confidence: input.confidence, method: input.method)
            if sources.contains(where: { $0.id == input.source.id }) == false { sources.append(input.source) }
            guard let length = input.source.duration, length > .zero else { throw EditError.invalid("“\(input.label)” has no length.") }
            let duration = max(frameDuration, settings.frameRate.floor(length))
            if member.hasPicture, firstCamera {
                firstCamera = false
                var clip = Clip(content: .media(source: input.source.id), start: origin + member.offset, duration: duration)
                clip.audio.isEnabled = false
                clip.multicam = MulticamStamp(group: group.id, angle: member.label)
                try place(clip, on: programTrack)
            }
            if member.hasSound {
                let track = addTrack(.audio, name: uniqueTrackName(member.label))
                member.track = track
                var clip = Clip(content: .media(source: input.source.id), start: origin + member.offset, duration: duration)
                clip.multicam = MulticamStamp(group: group.id, angle: member.label)
                try place(clip, on: track)
            }
            group.members.append(member)
        }
        multicams = (multicams ?? []) + [group]
        return group.id
    }

    private func uniqueTrackName(_ wanted: String) -> String {
        guard tracks.contains(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) else { return wanted }
        var n = 2
        while tracks.contains(where: { $0.name.caseInsensitiveCompare("\(wanted) \(n)") == .orderedSame }) { n += 1 }
        return "\(wanted) \(n)"
    }

    private mutating func place(_ clip: Clip, on id: TrackID) throws {
        guard let t = trackIndex(id) else { throw EditError.trackNotFound }
        guard clip.start >= .zero else { throw EditError.invalid("The group would start before zero.") }
        tracks[t].place(clip)
    }

    /// What `switchAngle` did to one range.
    struct AngleSwitch: Equatable, Sendable {
        var applied: TimeRange?
        /// The part of the request the angle wasn't recording for.
        var skipped: [TimeRange] = []
    }

    /// Shows `angle` on the group's program track over `range` (timeline time). The angle
    /// is only used where it was recording; the rest of the range is left as it was and
    /// reported as skipped.
    @discardableResult
    mutating func switchAngle(group id: MulticamID, to angle: String, range: TimeRange) throws -> AngleSwitch {
        guard let g = multicam(id) else { throw EditError.invalid("No such multicam group.") }
        guard let member = g.member(angle), member.hasPicture else {
            let cameras = g.members.filter(\.hasPicture).map(\.label).joined(separator: ", ")
            throw EditError.invalid("“\(angle)” isn't a camera of this group. Cameras: \(cameras).")
        }
        guard let t = trackIndex(g.program) else { throw EditError.trackNotFound }
        if tracks[t].isLocked { throw EditError.trackLocked(tracks[t].name) }
        guard let length = sources.first(where: { $0.id == member.source })?.duration else { throw EditError.sourceNotFound }
        let want = TimeRange(start: snap(range.start), end: snap(range.end))
        guard want.duration >= frameDuration else { throw EditError.invalid("The range is shorter than a frame.") }
        let recorded = TimeRange(start: g.origin + member.offset, duration: settings.frameRate.floor(length))
        guard let hit = want.intersection(recorded), hit.duration >= frameDuration else {
            return AngleSwitch(applied: nil, skipped: [want])
        }
        var result = AngleSwitch(applied: hit)
        if want.start < hit.start { result.skipped.append(TimeRange(start: want.start, end: hit.start)) }
        if hit.end < want.end { result.skipped.append(TimeRange(start: hit.end, end: want.end)) }
        // Keep the look of what is being replaced: its framing and effects belong to the shot, not the camera.
        let template = tracks[t].clips.first { $0.range.contains(hit.start) } ?? tracks[t].clips.first { $0.multicam?.group == id }
        var clip = Clip(
            content: .media(source: member.source), start: hit.start, duration: hit.duration,
            sourceStart: hit.start - g.origin - member.offset)
        if let template {
            clip.transform = template.transform
            clip.effects = template.effects
            clip.isEnabled = template.isEnabled
        }
        clip.audio.isEnabled = false
        clip.multicam = MulticamStamp(group: id, angle: member.label)
        var regroup = Regroup()
        tracks[t].clear(hit, regroup: &regroup)
        tracks[t].place(clip)
        return result
    }

    /// The program as run-length rows: which angle plays when.
    func multicamProgram(_ id: MulticamID) -> [(angle: String, range: TimeRange)] {
        guard let g = multicam(id), let t = track(g.program) else { return [] }
        var rows: [(angle: String, range: TimeRange)] = []
        for clip in t.clips {
            guard let stamp = clip.multicam, stamp.group == id else { continue }
            if let last = rows.last, last.angle == stamp.angle, last.range.end == clip.start {
                rows[rows.count - 1].range.duration = clip.end - last.range.start
            } else {
                rows.append((stamp.angle, clip.range))
            }
        }
        return rows
    }

    /// Takes the group apart: the clips and tracks stay exactly where they are.
    mutating func dissolveMulticam(_ id: MulticamID) throws {
        guard multicam(id) != nil else { throw EditError.invalid("No such multicam group.") }
        for t in tracks.indices {
            for c in tracks[t].clips.indices where tracks[t].clips[c].multicam?.group == id { tracks[t].clips[c].multicam = nil }
        }
        multicams?.removeAll { $0.id == id }
        if multicams?.isEmpty == true { multicams = nil }
    }
}
