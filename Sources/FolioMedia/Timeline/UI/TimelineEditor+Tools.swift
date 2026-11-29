import AppKit
import FolioKit

// The transcript panel and the Tools menu: each analysis runs off the main actor as a
// status-bar chip, and its result lands in the project as one undo step.
extension TimelineEditor {
    /// A source as it can be read now, or `nil` (with an alert) when it’s missing.
    func readableURL(_ source: MediaSource) -> URL? {
        switch source.resolve() {
        case .found(let url), .moved(let url), .changed(let url): return url
        case .missing:
            report(FolioError("Relink it in the media bin first."), title: "“\(source.name)” can’t be found")
            return nil
        }
    }

    /// Sources with sound that are on the timeline.
    var spokenSources: [MediaSource] {
        let used = Set(project.tracks.flatMap(\.clips).compactMap(\.sourceID))
        return project.sources.filter { used.contains($0.id) && ($0.hasAudio || $0.kind == .audio) }
    }

    /// The media clips a tool works on: the selection, or every media clip on the primary
    /// storyline when nothing is selected.
    func toolClips(video: Bool) -> [(clip: Clip, source: MediaSource)] {
        let clips = selection.isEmpty ? (project.tracks.first?.clips ?? []) : selectedClips
        return clips.compactMap { clip in
            guard clip.content.usesSourceTime, let source = clip.sourceID.flatMap(project.source) else { return nil }
            let fits = video ? source.kind == .video : (source.hasAudio || source.kind == .audio)
            return fits ? (clip, source) : nil
        }
    }

    /// `toolClips` with their files, skipping (and reporting) missing media.
    func toolFiles(video: Bool) -> [(clip: Clip, url: URL)] {
        toolClips(video: video).compactMap { c in readableURL(c.source).map { (c.clip, $0) } }
    }

    // MARK: Transcript and captions

    private func transcripts(
        _ sources: [(MediaSource, URL)], progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [Transcript] {
        var result: [Transcript] = []
        let count = Double(sources.count)
        for (n, (source, url)) in sources.enumerated() {
            result.append(try await Transcriber.transcribe(url, source: source.id) { _, f in progress((Double(n) + f) / count) })
        }
        return result
    }

    private var spokenFiles: [(MediaSource, URL)] { spokenSources.compactMap { s in readableURL(s).map { (s, $0) } } }

    /// Transcribes every source with sound, then lays captions over the timeline.
    func autoCaptions() {
        let sources = spokenFiles
        guard sources.isEmpty == false else {
            return report(FolioError("Add a clip with sound to the timeline first."), title: "Nothing to caption")
        }
        runActivity("Transcribing") { progress in
            self.applyCaptions(try await self.transcripts(sources, progress: progress))
        }
    }

    /// Stores the transcripts and replaces their sources’ automatic cues.
    func applyCaptions(_ transcripts: [Transcript]) {
        perform("Auto Captions") { p in
            for t in transcripts { p.setTranscript(t) }
            if p.captions.isEmpty { p.captions.append(CaptionTrack()) }
            let rules = CueSplitter.Rules(style: p.captions[0].style)
            let sources = Set(transcripts.map(\.sourceID))
            p.captions[0].cues.removeAll { $0.source.map(sources.contains) ?? false }
            p.captions[0].cues += transcripts.flatMap { CueSplitter.cues(for: $0, rules: rules) }
        }
        inspectorTab = .captions
    }

    /// Transcribes without touching captions, for the transcript panel.
    func transcribe() {
        let sources = spokenFiles
        guard sources.isEmpty == false else { return NSSound.beep() }
        runActivity("Transcribing") { progress in
            let found = try await self.transcripts(sources, progress: progress)
            self.perform("Transcribe") { p in for t in found { p.setTranscript(t) } }
        }
    }

    /// Text-based editing: cuts the selected words (indices into `timelineWords()`) out of
    /// every clip they play in.
    func deleteWords(_ indices: Set<Int>) {
        let ranges = TranscriptEditing.ranges(of: project.timelineWords(), selected: indices)
        guard ranges.isEmpty == false else { return }
        perform(indices.count == 1 ? "Delete Word" : "Delete Words") { try $0.cut(wordRanges: ranges, protecting: $0.bedTracks) }
    }

    func removeFillerWords() {
        let ranges = project.transcripts.flatMap { t in
            TranscriptEditing.timelineRanges(FillerWords.find(in: t).map(\.range), source: t.sourceID, in: project)
        }
        guard ranges.isEmpty == false else {
            return report(FolioError("The transcript has no “um”, “uh” or set-off “like”."), title: "No filler words found")
        }
        perform("Remove Filler Words") { try $0.cut(wordRanges: ranges, protecting: $0.bedTracks) }
    }

    func removeRepeatedWords() {
        let words = project.timelineWords()
        let found = RepeatedWords.find(in: words)
        guard found.isEmpty == false else {
            return report(FolioError("No stutters or restarts were found in the transcript."), title: "No repeated words found")
        }
        let ranges = TranscriptEditing.ranges(of: words, selected: found)
        perform("Remove Repeated Words") { try $0.cut(wordRanges: ranges, protecting: $0.bedTracks) }
    }

    /// Cuts the quiet stretches out of the dialogue; music and effects tracks play on untouched.
    func removeSilences() {
        let dialogue = project.dialogueSources
        let sources = spokenFiles.filter { dialogue.contains($0.0.id) }
        guard sources.isEmpty == false else { return NSSound.beep() }
        runActivity("Finding silences") { progress in
            var ranges: [TimeRange] = []
            let count = Double(sources.count)
            for (n, (source, url)) in sources.enumerated() {
                let quiet = try await Silence.ranges(in: url) { progress((Double(n) + $0) / count) }
                ranges += TranscriptEditing.timelineRanges(quiet, source: source.id, in: self.project)
            }
            guard ranges.isEmpty == false else { return }
            // Silence ranges already keep their own padding.
            self.perform("Remove Silences") { try $0.cut(wordRanges: ranges, padding: .zero, protecting: $0.bedTracks) }
        }
    }

    // MARK: Tools menu

    /// Splits each clip where a new shot starts.
    func detectScenes() {
        let work = toolFiles(video: true)
        guard work.isEmpty == false else { return NSSound.beep() }
        runActivity("Detecting scenes") { progress in
            var cuts: [(TrackID, Time)] = []
            let count = Double(work.count)
            for (n, (clip, url)) in work.enumerated() {
                let times = try await SceneDetection.cuts(in: url) { progress((Double(n) + $0) / count) }
                guard let t = self.project.location(of: clip.id)?.track else { continue }
                cuts += TranscriptEditing.timelineTimes(times, in: clip).map { (self.project.tracks[t].id, $0) }
            }
            guard cuts.isEmpty == false else { return }
            self.perform("Detect Scenes") { p in
                for (track, at) in cuts { _ = try p.split(at: at, tracks: [track]) }
            }
        }
    }

    /// A marker on every beat of the selected clip (or the first music clip).
    func addBeatMarkers() {
        let candidates = selection.isEmpty ? (project.tracks.first { $0.kind == .audio }?.clips ?? []) : selectedClips
        guard let clip = candidates.first(where: { $0.content.usesSourceTime }), let source = clip.sourceID.flatMap(project.source),
            let url = readableURL(source)
        else { return NSSound.beep() }
        runActivity("Finding beats") { progress in
            let onsets = try await BeatDetection.onsets(in: url, progress: progress)
            let times = TranscriptEditing.timelineTimes(onsets.map(\.time), in: clip)
            self.perform("Add Beat Markers") { p in for t in times { p.addMarker(at: t, name: "Beat") } }
        }
    }

    /// Sets each clip’s volume so it measures −14 LUFS (the streaming target).
    func normalizeLoudness() {
        let work = toolFiles(video: false)
        guard work.isEmpty == false else { return NSSound.beep() }
        runActivity("Measuring loudness") { progress in
            var gains: [ClipID: Double] = [:]
            let count = Double(work.count)
            for (n, (clip, url)) in work.enumerated() {
                let m = try await Loudness.measure(url) { progress((Double(n) + $0) / count) }
                gains[clip.id] = AudioSettings.gain(decibels: Loudness.normalizationGain(for: m))
            }
            self.updateClips("Normalize Loudness", Set(gains.keys)) { clip in clip.audio.volume.setConstant(gains[clip.id] ?? 1) }
        }
    }

    func removeBackground(_ subject: BackgroundSubject) {
        addEffect(.removeBackground(subject), name: "Remove Background", title: "Finding the subject") { url, progress in
            var parameters = Segmentation.Parameters()
            parameters.subject = subject
            _ = try await Segmentation.maskMovie(for: url, parameters: parameters, progress: progress)
        }
    }

    func stabilize() {
        addEffect(.stabilize(), name: "Stabilize", title: "Stabilizing") { url, progress in
            _ = try await Stabilizer.motion(in: url, progress: progress)
        }
    }

    /// Blurs every face, following it through the clip.
    func redactFaces() {
        let work = toolFiles(video: true)
        guard work.isEmpty == false else { return NSSound.beep() }
        runActivity("Finding faces") { progress in
            var found: [ClipID: [RedactRegion]] = [:]
            let count = Double(work.count)
            for (n, (clip, url)) in work.enumerated() {
                let tracks = try await FaceTracker.tracks(in: url) { progress((Double(n) + $0) / count) }
                let regions = tracks.compactMap { FaceTracker.region(for: $0, in: clip) }
                if regions.isEmpty == false { found[clip.id] = regions }
            }
            guard found.isEmpty == false else {
                return self.report(FolioError("No faces were found in the clip."), title: "Nothing to blur")
            }
            self.updateClips("Blur Faces", Set(found.keys)) { clip in
                clip.effects.removeAll { effect in
                    if case .redact = effect.kind { return true }
                    return false
                }
                clip.effects.append(Effect(.redact(found[clip.id] ?? [])))
            }
        }
    }

    func isolateVoice() {
        let work = toolFiles(video: false)
        guard work.isEmpty == false else { return NSSound.beep() }
        updateClips("Isolate Voice", Set(work.map(\.clip.id))) { $0.audio.isolateVoice = true }
        let files = Array(Set(work.map(\.url)))
        runActivity("Isolating voice") { progress in
            let count = Double(files.count)
            for (n, url) in files.enumerated() {
                _ = try await VoiceIsolation.isolate(url) { progress((Double(n) + $0) / count) }
            }
        }
    }

    /// Reduces steady background noise (hiss, hum, fans) in the selected clips by `strength`
    /// (0…1); `nil` or 0 turns it off. The cleaned sound is rendered once and cached.
    func reduceNoise(_ strength: Double?) {
        let work = toolFiles(video: false)
        guard work.isEmpty == false else { return NSSound.beep() }
        let on = (strength ?? 0) > 0
        updateClips(on ? "Reduce Noise" : "Stop Reducing Noise", Set(work.map(\.clip.id))) { $0.audio.noiseReduction = on ? strength : nil }
        guard let strength, on else { return }
        let inputs = Array(Set(work.map { c in c.clip.audio.isolateVoice ? (VoiceIsolation.cachedFile(for: c.url) ?? c.url) : c.url }))
        runActivity("Reducing noise") { progress in
            let count = Double(inputs.count)
            for (n, url) in inputs.enumerated() {
                _ = try await SpectralDenoise.render(url, strength: strength) { progress((Double(n) + $0) / count) }
            }
        }
    }

    /// Plays the selected clips backwards (or forwards again), rendering reversed copies once.
    func reverse() {
        let work = toolFiles(video: true) + toolFiles(video: false).filter { c in c.clip.sourceID.flatMap(project.source)?.kind == .audio }
        guard let first = work.first else { return NSSound.beep() }
        let reversed = first.clip.retime.reversed == false
        perform(reversed ? "Reverse Clip" : "Play Forward") { p in for c in work { try p.setReversed(c.clip.id, reversed) } }
        guard reversed else { return }
        let files = Array(Set(work.map(\.url)))
        runActivity("Reversing") { progress in
            let count = Double(files.count)
            for (n, url) in files.enumerated() {
                _ = try await Reverse.media(of: url) { progress((Double(n) + $0) / count) }
            }
        }
    }

    /// Adds `kind` to the tool clips straight away (it renders unprocessed until ready),
    /// then runs the analysis it needs.
    private func addEffect(
        _ kind: EffectKind, name: String, title: String,
        prepare: @escaping (URL, @escaping @Sendable (Double) -> Void) async throws -> Void
    ) {
        let work = toolFiles(video: true)
        guard work.isEmpty == false else { return NSSound.beep() }
        updateClips(name, Set(work.map(\.clip.id))) { clip in
            if clip.effects.contains(where: { $0.kind == kind }) == false { clip.effects.append(Effect(kind)) }
        }
        let files = Array(Set(work.map(\.url)))
        runActivity(title) { progress in
            let count = Double(files.count)
            for (n, url) in files.enumerated() {
                try await prepare(url) { progress((Double(n) + $0) / count) }
            }
        }
    }

    // MARK: Recording

    /// The Record menu: opens the record panel (`Timeline/Capture`) for this window.
    func record(_ kind: RecordingKind) {
        guard let onRecord else { return NSSound.beep() }
        onRecord(kind, playhead)
    }
}

/// Text-based editing math, kept pure for tests.
nonisolated enum TranscriptEditing {
    /// One timeline range per run of adjacent selected words (indices into `words`), from
    /// the first word’s start to the last word’s end, so the pauses between them go too.
    static func ranges(of words: [TimelineWord], selected: Set<Int>) -> [TimeRange] {
        var result: [TimeRange] = []
        var previous: Int?
        for i in selected.sorted() where words.indices.contains(i) {
            if let p = previous, p == i - 1, let last = result.last {
                result[result.count - 1] = TimeRange(start: last.start, end: max(last.end, words[i].range.end))
            } else {
                result.append(words[i].range)
            }
            previous = i
        }
        return result
    }

    /// Where stretches of `source` (source time) play on the timeline.
    static func timelineRanges(_ ranges: [TimeRange], source: SourceID, in project: Project) -> [TimeRange] {
        ranges.flatMap { project.timelineRanges(forSource: source, range: $0) }
    }

    /// Source times inside `clip`, as timeline times strictly inside it (cut points).
    static func timelineTimes(_ times: [Time], in clip: Clip) -> [Time] {
        let tick = Time(value: 1, timescale: 1000)
        return times.compactMap { clip.timelineRange(forSource: TimeRange(start: $0, duration: tick))?.start }
            .filter { $0 > clip.start && $0 < clip.end }
    }
}
