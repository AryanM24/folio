import Foundation

nonisolated extension Project {
    /// Sources that carry the dialogue: the sound of picture clips, whatever sits on the
    /// first audio track, and anything already transcribed, less what only plays on a
    /// ducked (music) track.
    var dialogueSources: Set<SourceID> {
        var found = Set<SourceID>()
        for (t, track) in tracks.enumerated() where track.ducking == nil {
            let first = tracks.firstIndex { $0.kind == .audio } == t
            for clip in track.clips {
                guard let id = clip.sourceID, let media = source(id) else { continue }
                if first || (track.kind.isVisual && media.hasAudio) { found.insert(id) }
            }
        }
        for t in transcripts { found.insert(t.sourceID) }
        let ducked = Set(tracks.filter { $0.ducking != nil }.flatMap(\.clips).compactMap(\.sourceID))
        let spoken = Set(tracks.filter { $0.ducking == nil }.flatMap(\.clips).compactMap(\.sourceID))
        return found.subtracting(ducked.subtracting(spoken))
    }

    /// Audio tracks that hold music or effects rather than speech: ducked tracks, and
    /// audio tracks none of whose clips plays a dialogue source. Silence and word cuts
    /// leave them alone.
    var bedTracks: Set<TrackID> {
        let dialogue = dialogueSources
        return Set(
            tracks.filter { track in
                guard track.kind == .audio, !track.clips.isEmpty else { return false }
                if track.ducking != nil { return true }
                return !track.clips.contains { $0.sourceID.map(dialogue.contains) ?? false }
            }.map(\.id))
    }

    /// End of the last clip outside `beds`: how long the dialogue runs.
    func duration(excluding beds: Set<TrackID>) -> Time {
        tracks.filter { !beds.contains($0.id) }.map(\.end).max() ?? .zero
    }
}
