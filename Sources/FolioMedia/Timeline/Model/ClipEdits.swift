import Foundation

// Clip-level edits that don't ripple: duration, replacing media, linking, copying settings.

nonisolated extension Project {
    /// Changes the length of a clip by moving its end (the start stays), like trimming it.
    /// Without `ripple`, the clip can't grow into its neighbour.
    @discardableResult
    mutating func setDuration(_ id: ClipID, to duration: Time, ripple: Bool = false) throws -> Time {
        guard let clip = clip(id) else { throw EditError.clipNotFound }
        guard duration >= frameDuration else { throw EditError.invalid("A clip is at least one frame long.") }
        try trim(id, edge: .end, to: clip.start + snap(duration), ripple: ripple)
        return self.clip(id)?.duration ?? .zero
    }

    /// Plays `new` in place of a clip's media (and of the clips linked to it that share the
    /// media), keeping timing, framing, effects and keyframes. The new file must be the same
    /// kind, have sound where a clip needs it, and be long enough for what the clip plays.
    @discardableResult
    mutating func swapMedia(_ id: ClipID, to new: MediaSource) throws -> [ClipID] {
        guard let target = clip(id), let old = target.sourceID else { throw EditError.invalid("Only clips of a file can swap media.") }
        guard let oldSource = source(old) else { throw EditError.sourceNotFound }
        guard oldSource.kind == new.kind else {
            throw EditError.invalid("“\(new.name)” is \(new.kind.rawValue) and the clip's media is \(oldSource.kind.rawValue).")
        }
        let members = expandingGroups([id]).filter { clip($0)?.sourceID == old }
        for member in members {
            guard let (t, i) = location(of: member) else { continue }
            guard !tracks[t].isLocked else { throw EditError.trackLocked(tracks[t].name) }
            let c = tracks[t].clips[i]
            if tracks[t].kind == .audio, !(new.kind == .audio || new.hasAudio) { throw EditError.invalid("“\(new.name)” has no sound.") }
            if let length = new.duration {
                switch c.content {
                case .media:
                    if c.sourceRange.end > length {
                        throw EditError.invalid("“\(new.name)” is shorter than the part of the media this clip plays.")
                    }
                case .freeze(_, let at):
                    if at > length { throw EditError.invalid("“\(new.name)” is shorter than the frozen frame's time.") }
                default: break
                }
            }
        }
        if sources.contains(where: { $0.id == new.id }) == false { sources.append(new) }
        for member in members {
            guard let (t, i) = location(of: member) else { continue }
            switch tracks[t].clips[i].content {
            case .media: tracks[t].clips[i].content = .media(source: new.id)
            case .image: tracks[t].clips[i].content = .image(source: new.id)
            case .freeze(_, let at): tracks[t].clips[i].content = .freeze(source: new.id, at: at)
            default: break
            }
        }
        return Array(members)
    }

    /// Links clips so they move, delete and copy together (picture and its sound).
    @discardableResult
    mutating func link(_ ids: Set<ClipID>) throws -> GroupID {
        for id in ids {
            guard let (t, _) = location(of: id) else { throw EditError.clipNotFound }
            guard !tracks[t].isLocked else { throw EditError.trackLocked(tracks[t].name) }
        }
        return try group(ids)
    }

    /// Dissolves the link of each clip's whole group.
    mutating func unlink(_ ids: Set<ClipID>) throws {
        for id in ids {
            guard let (t, _) = location(of: id) else { throw EditError.clipNotFound }
            guard !tracks[t].isLocked else { throw EditError.trackLocked(tracks[t].name) }
        }
        ungroup(ids)
    }

    /// Moves a track to `index` (0 is the primary storyline, which stays where it is).
    /// Among picture tracks a higher index is drawn on top.
    mutating func moveTrack(_ id: TrackID, to index: Int) throws {
        guard let from = trackIndex(id) else { throw EditError.trackNotFound }
        guard from > 0 else { throw EditError.invalid("The primary storyline can't be moved.") }
        guard index >= 1, index < tracks.count else { throw EditError.invalid("Track positions run from 1 to \(tracks.count - 1).") }
        tracks.insert(tracks.remove(at: from), at: index)
    }

    mutating func sortMarkers() {
        markers = markers.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
    }
}
