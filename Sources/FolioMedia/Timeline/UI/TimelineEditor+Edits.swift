import AVFoundation
import AppKit
import FolioKit
import UniformTypeIdentifiers

// Timeline edits as the menus, keys and inspector call them. Each is one undo step.
extension TimelineEditor {
    /// The selected clips, in timeline order.
    var selectedClips: [Clip] {
        project.tracks.flatMap(\.clips).filter { selection.contains($0.id) }.sorted { $0.start < $1.start }
    }

    /// The one selected clip the inspector edits.
    var inspectedClip: Clip? { selection.count == 1 ? selectedClips.first : nil }

    /// What the playhead edits act on: the selection, or else the clip under the playhead
    /// on the primary storyline.
    private var targets: [Clip] {
        if !selection.isEmpty { return selectedClips }
        return project.tracks.first?.clips.filter { $0.range.contains(playhead) } ?? []
    }

    // MARK: Cut

    /// ⌘B: splits the selected clips at the playhead, or every track when nothing is selected.
    func splitAtPlayhead() {
        let at = playhead
        if selection.isEmpty {
            perform("Split Clips") { try $0.split(at: at) }
        } else {
            let ids = selectedClips.filter { $0.range.contains(at) && $0.start != at }.map(\.id)
            guard !ids.isEmpty else { return NSSound.beep() }
            perform("Split Clip") { p in for id in ids { _ = try p.split(id, at: at) } }
        }
    }

    /// The blade tool: a click splits that clip there.
    func blade(_ id: ClipID, at time: Time) {
        perform("Split Clip") { _ = try $0.split(id, at: time) }
    }

    func rippleDelete() {
        guard !selection.isEmpty else { return NSSound.beep() }
        let ids = selection
        perform("Delete") { try $0.rippleDelete(clips: ids) }
        selection = []
    }

    /// Removes the clips and leaves a gap.
    func lift() {
        guard !selection.isEmpty else { return NSSound.beep() }
        let ids = selection
        perform("Lift") { try $0.lift(clips: ids) }
        selection = []
    }

    /// ⌥[ and ⌥]: moves the clip’s edge to the playhead. Ripples on the primary storyline.
    func trimToPlayhead(_ edge: TrimEdge) {
        let at = playhead
        let clips = targets.filter { $0.start < at && at < $0.end }
        guard !clips.isEmpty else { return NSSound.beep() }
        perform(edge == .start ? "Trim Start" : "Trim End") { p in
            for clip in clips {
                let ripple = p.location(of: clip.id)?.track == 0
                _ = try p.trim(clip.id, edge: edge, to: at, ripple: ripple)
            }
        }
        if edge == .start, let first = clips.first, project.location(of: first.id)?.track == 0 { seek(to: first.start) }
    }

    // MARK: Markers

    func addMarker(kind: Marker.Kind = .standard) {
        let at = playhead
        let n = project.markers.filter { $0.kind == kind }.count + 1
        let name = kind == .chapter ? "Chapter \(n)" : "Marker \(n)"
        perform(kind == .chapter ? "Add Chapter" : "Add Marker") { $0.addMarker(at: at, name: name, kind: kind) }
    }

    func renameMarker(_ id: MarkerID, to name: String) {
        perform("Rename Marker") { p in
            if let i = p.markers.firstIndex(where: { $0.id == id }) { p.markers[i].name = name }
        }
    }

    func removeMarker(_ id: MarkerID) {
        perform("Delete Marker") { $0.removeMarkers([id]) }
    }

    /// Jumps to the next (or previous) marker or edit point.
    func jump(forward: Bool) {
        let points = Snapping.targets(in: project, playhead: playhead).filter { $0 != playhead } + [project.duration]
        let next = forward ? points.filter { $0 > playhead }.min() : points.filter { $0 < playhead }.max()
        if let next { seek(to: next) }
    }

    // MARK: Time

    func freezeFrame() {
        let at = playhead
        guard let clip = targets.first(where: { $0.range.contains(at) }), let t = project.location(of: clip.id)?.track else {
            return NSSound.beep()
        }
        let track = project.tracks[t].id
        perform("Freeze Frame") { _ = try $0.freezeFrame(at: at, track: track, duration: Time(value: 2, timescale: 1)) }
    }

    func setSpeed(_ speed: Rational) {
        let ids = selectedClips.filter(\.content.usesSourceTime).map(\.id)
        guard !ids.isEmpty else { return NSSound.beep() }
        perform("Change Speed") { p in for id in ids { try p.setSpeed(id, speed) } }
    }

    func detachAudio() {
        let ids = selectedClips.map(\.id)
        guard !ids.isEmpty else { return NSSound.beep() }
        perform("Detach Audio") { p in for id in ids { _ = try p.detachAudio(id) } }
    }

    // MARK: Titles and transitions

    /// A title at the playhead, on the first title track (made if there’s none).
    func addTitle(_ text: String = "Title") {
        let at = playhead
        let id = perform("Add Title") { p -> ClipID? in
            let track = p.tracks.first { $0.kind == .title }?.id ?? p.addTrack(.title, name: "Titles")
            let clip = Clip(content: .title(Title(text: text)), duration: Time(value: 3, timescale: 1))
            return try p.overwrite([clip], at: at, track: track).first
        }
        if let id = id ?? nil {
            selection = [id]
            inspectorTab = .text
        }
    }

    /// Puts `kind` on the selected clip’s start (centred on the cut when a clip butts it).
    func addTransition(_ kind: ClipTransition.Kind, duration: Time = Time(value: 1, timescale: 1)) {
        let clips = selectedClips.isEmpty ? targets : selectedClips
        guard !clips.isEmpty else { return NSSound.beep() }
        perform("Add Transition") { p in
            for clip in clips { _ = try p.setTransition(ClipTransition(kind: kind, duration: duration), on: clip.id, edge: .start) }
        }
    }

    // MARK: Clipboard

    func copySelection() {
        guard let bundle = project.copy(selection), let data = try? JSONEncoder().encode(bundle) else { return NSSound.beep() }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(data, forType: NSPasteboard.PasteboardType(ClipBundle.pasteboardType))
    }

    func cutSelection() {
        copySelection()
        rippleDelete()
    }

    func paste() {
        guard let data = NSPasteboard.general.data(forType: NSPasteboard.PasteboardType(ClipBundle.pasteboardType)),
            let bundle = try? JSONDecoder().decode(ClipBundle.self, from: data)
        else { return NSSound.beep() }
        let at = playhead
        let lane = selectedClips.first.flatMap { project.location(of: $0.id)?.track } ?? 0
        let track = project.tracks[lane].id
        if let ids = perform("Paste", { try $0.paste(bundle, at: at, track: track) }) { selection = Set(ids) }
    }

    func duplicateSelection() {
        let ids = selection
        if let new = perform("Duplicate", { try $0.duplicate(ids) }) { selection = Set(new) }
    }

    // MARK: Selection

    func selectAll() { selection = Set(project.tracks.flatMap(\.clips).map(\.id)) }

    /// ↑/↓: the previous or next clip on the selected clip’s track (the primary storyline
    /// when nothing is selected), with the playhead at its start.
    func selectClip(next: Bool) {
        let t = selectedClips.first.flatMap { project.location(of: $0.id)?.track } ?? 0
        guard project.tracks.indices.contains(t) else { return }
        let clips = project.tracks[t].clips
        let current = selectedClips.first?.start ?? playhead
        let pick = next ? clips.first { $0.start > current } : clips.last { $0.start < current }
        guard let pick else { return NSSound.beep() }
        selection = [pick.id]
        seek(to: pick.start)
    }

    // MARK: Project settings and tracks

    func setCanvas(_ preset: AspectPreset) {
        let shortEdge = min(project.settings.canvas.width, project.settings.canvas.height)
        perform("Change Canvas") { $0.settings.canvas = CanvasSize(preset, shortEdge: shortEdge) }
    }

    func addTrack(_ kind: Track.Kind) {
        perform("Add Track") { _ = $0.addTrack(kind) }
    }

    func toggle(_ keyPath: WritableKeyPath<Track, Bool>, track t: Int, name: String) {
        perform(name) { $0.tracks[t][keyPath: keyPath].toggle() }
    }

    /// Edits clips in place (inspector changes), skipping locked tracks.
    func updateClips(_ name: String, _ ids: Set<ClipID>, _ body: (inout Clip) -> Void) {
        perform(name) { p in
            for id in ids {
                guard let (t, i) = p.location(of: id), !p.tracks[t].isLocked else { continue }
                var clip = p.tracks[t].clips[i]
                body(&clip)
                p.tracks[t].clips[i] = clip
            }
        }
    }

    // MARK: Media

    /// Adds files to the project, and to the end of the timeline when `append` (V1 for
    /// pictures, A1 for sound), as one undo step.
    func importMedia(_ urls: [URL], append: Bool = true) async {
        var sources: [MediaSource] = []
        for url in urls {
            do {
                sources.append(try await MediaImport.source(for: url))
            } catch {
                report(error, title: "Couldn’t import “\(url.lastPathComponent)”")
            }
        }
        guard !sources.isEmpty else { return }
        perform("Import Media") { p in
            p.sources += sources
            guard append else { return }
            for source in sources {
                let clip = Clip(source: source, frameRate: p.frameRate)
                try p.append([clip], track: Self.lane(for: source, in: &p))
            }
        }
    }

    /// Puts a source from the bin on the timeline at the playhead, pushing later clips along.
    func place(_ source: MediaSource) {
        let at = playhead
        perform("Add Clip") { p in
            let clip = Clip(source: source, frameRate: p.frameRate)
            _ = try p.insert([clip], at: at, track: Self.lane(for: source, in: &p))
        }
    }

    /// Files dragged onto the timeline (from the bin or Finder) land at `time`. Files already
    /// in the project are reused; others are imported first.
    func drop(_ urls: [URL], at time: Time, track: Int?) async {
        var sources: [MediaSource] = []
        var imported: [MediaSource] = []
        for url in urls {
            // A missing file isn't reused: importing it fails and says so, like the bin's + button refusing it.
            if let known = project.sources.first(where: { $0.path == url.path(percentEncoded: false) }), known.resolve() != .missing {
                sources.append(known)
                continue
            }
            do {
                let source = try await MediaImport.source(for: url)
                sources.append(source)
                imported.append(source)
            } catch {
                report(error, title: "Couldn’t import “\(url.lastPathComponent)”")
            }
        }
        place(sources, adding: imported, at: time, track: track)
    }

    /// Inserts `sources` end to end at `time`, pushing later clips along, as one undo step.
    /// Each goes on track index `track` when it suits it (pictures on a visual track, sound
    /// on audio), otherwise where `place(_:)` would put it. `imported` join the bin.
    func place(_ sources: [MediaSource], adding imported: [MediaSource] = [], at time: Time, track: Int?) {
        guard !sources.isEmpty else { return }
        perform(sources.count == 1 ? "Add Clip" : "Add Clips") { p in
            p.sources += imported
            var at = time
            for source in sources {
                let fits = track.map { p.tracks.indices.contains($0) && p.tracks[$0].kind.isVisual == (source.kind != .audio) } ?? false
                let lane = fits ? p.tracks[track!].id : Self.lane(for: source, in: &p)
                let clip = Clip(source: source, frameRate: p.frameRate)
                try p.insert([clip], at: at, track: lane)
                at = at + clip.duration
            }
        }
    }

    /// Pictures go on V1, sound on the first audio track (made if there’s none).
    static func laneID(for source: MediaSource, in p: inout Project) throws -> TrackID { lane(for: source, in: &p) }

    private static func lane(for source: MediaSource, in p: inout Project) -> TrackID {
        guard source.kind == .audio else { return p.tracks[0].id }
        return p.tracks.first { $0.kind == .audio }?.id ?? p.addTrack(.audio)
    }

    func chooseMedia() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.movie, .audio, .image]
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await importMedia(urls) }
    }

    /// Sources that can’t be found where they were.
    var missingSources: [MediaSource] { project.sources.filter { $0.resolve() == .missing } }

    /// Asks for the file, then relinks it and any other missing media found in the same folder.
    func relink(_ id: SourceID) {
        guard let source = project.source(id) else { return }
        let panel = NSOpenPanel()
        panel.message = "Locate “\(source.name)”"
        panel.prompt = "Relink"
        panel.directoryURL = source.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        relink(id, to: url)
    }

    func relink(_ id: SourceID, to url: URL) {
        let folder = url.deletingLastPathComponent()
        let others = missingSources.filter { $0.id != id }.compactMap { s in s.findMatch(in: folder).map { (s.id, $0) } }
        perform("Relink Media") { p in
            try p.relink(id, to: url)
            for (other, match) in others { try p.relink(other, to: match) }
        }
    }
}

/// Reads what a project needs to know about a file (length, frame rate, size, sound)
/// from its headers only; nothing is decoded.
nonisolated enum MediaImport {
    static func source(for url: URL) async throws -> MediaSource {
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .image) == true {
            let image = CGImageSourceCreateWithURL(url as CFURL, nil)
            let props = image.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
            var source = try MediaSource(url: url, kind: .image, duration: nil, hasAudio: false)
            source.width = props?[kCGImagePropertyPixelWidth] as? Int
            source.height = props?[kCGImagePropertyPixelHeight] as? Int
            return source
        }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let video = try await asset.loadTracks(withMediaType: .video).first
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        guard video != nil || audio != nil else {
            throw FolioError("“\(url.lastPathComponent)” has no picture or sound Folio can play.")
        }
        var rate: FrameRate?
        var width: Int?
        var height: Int?
        if let video {
            let (fps, size, transform) = try await video.load(.nominalFrameRate, .naturalSize, .preferredTransform)
            rate = frameRate(nearest: Double(fps))
            let shown = CGRect(origin: .zero, size: size).applying(transform)
            width = Int(abs(shown.width).rounded())
            height = Int(abs(shown.height).rounded())
        }
        var source = try MediaSource(
            url: url, kind: video == nil ? .audio : .video, duration: Time(duration), frameRate: rate, width: width, height: height,
            hasAudio: audio != nil)
        if let video, try await isAppleLog(video) { source.log = LogInput() }
        return source
    }

    /// Whether the track says it was shot in Apple Log (iPhone 15 Pro and later).
    static func isAppleLog(_ track: AVAssetTrack) async throws -> Bool {
        try await track.load(.formatDescriptions).contains { description in
            let value = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_LogTransferFunction)
            return (value as? String) == (kCMFormatDescriptionLogTransferFunction_AppleLog as String)
        }
    }

    /// The standard rate nearest a track’s nominal rate (29.97 reads as 29.969…).
    static func frameRate(nearest fps: Double) -> FrameRate? {
        guard fps > 0, let best = FrameRate.presets.min(by: { abs($0.perSecond - fps) < abs($1.perSecond - fps) }) else { return nil }
        return abs(best.perSecond - fps) < 0.05 ? best : FrameRate(Int32(fps.rounded()))
    }
}

extension TimelineEditor {
    func zoom(by factor: Double) { scale = scale.zoomed(by: factor) }

    /// The whole project across the visible timeline.
    func zoomToFit() { scale = TimelineScale.fitting(project.duration, width: visibleWidth - TimelineMetrics.headerWidth) }
}
