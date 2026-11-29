import AppKit
import FolioKit
import UniformTypeIdentifiers

/// History, timelines, project settings, layouts, links, ranges, tracks and multicam: the
/// editor's side of the structure features that agents also reach through ops.
extension TimelineEditor {
    // MARK: History

    var history: ProjectHistory? { fileURL.map(ProjectHistory.init(project:)) }

    func saveSnapshot(named name: String) {
        guard let history else { return NSSound.beep() }
        do { try history.saveSnapshot(name, project: try ProjectFile.encode(project), note: nil) } catch {
            report(error, title: "Couldn’t save the snapshot")
        }
    }

    /// Puts a snapshot back as one undo step; what was there is kept as an action, so it isn't lost.
    func restoreSnapshot(_ name: String) {
        guard let history else { return }
        do {
            let restored = try ProjectFile.decode(try history.read(try history.snapshot(name).file))
            try history.record(before: try ProjectFile.encode(project), summary: "restore snapshot “\(name)”")
            perform("Restore Snapshot") { $0 = restored }
        } catch { report(error, title: "Couldn’t restore the snapshot") }
    }

    /// Takes back an action (and the ones after it), the way the agent's undo does.
    func undoAction(_ id: String) {
        guard let history else { return }
        do {
            let restored = try ProjectFile.decode(try history.read(try history.action(id).file))
            let current = try ProjectFile.encode(project)
            let dropped = try history.dropActions(from: id)
            try history.record(before: current, summary: "undo \(dropped.joined(separator: ", "))")
            perform("Undo Action \(id)") { $0 = restored }
        } catch { report(error, title: "Couldn’t undo the action") }
    }

    func deleteSnapshot(_ name: String) {
        do { try history?.deleteSnapshot(name) } catch { report(error, title: "Couldn’t delete the snapshot") }
    }

    // MARK: Timelines

    func newTimeline(copying: Bool) {
        perform(copying ? "Duplicate Timeline" : "New Timeline") { p in
            _ = try p.addTimeline(from: copying ? p.activeTimelineID : nil)
        }
        selection = []
        seek(to: .zero)
    }

    func switchTimeline(_ id: TimelineID) {
        guard id != project.activeTimelineID else { return }
        perform("Switch Timeline") { try $0.switchTimeline(to: id) }
        selection = []
        seek(to: .zero)
    }

    func renameTimeline(_ id: TimelineID, to name: String) { perform("Rename Timeline") { try $0.renameTimeline(id, to: name) } }

    func deleteTimeline(_ id: TimelineID) {
        perform("Delete Timeline") { try $0.deleteTimeline(id) }
        selection = []
    }

    // MARK: Project settings

    var hasClips: Bool { project.tracks.contains { !$0.clips.isEmpty } }

    func setFrameRate(_ rate: FrameRate) {
        guard !hasClips else { return NSSound.beep() }
        perform("Change Frame Rate") { $0.settings.frameRate = rate }
    }

    func setResolution(width: Int, height: Int) {
        perform("Change Resolution") { $0.settings.canvas = CanvasSize(width: width, height: height) }
    }

    func setAspect(_ ratio: Double) {
        let c = project.settings.canvas
        let short = min(c.width, c.height)
        perform("Change Aspect Ratio") {
            $0.settings.canvas =
                ratio >= 1
                ? CanvasSize(width: Int((Double(short) * ratio).rounded()), height: short)
                : CanvasSize(width: short, height: Int((Double(short) / ratio).rounded()))
        }
    }

    func setColorSpace(_ space: ColorSpace) { perform("Change Colour Space") { $0.settings.colorSpace = space } }

    // MARK: Layouts, links, blend

    /// Whether the inspected clip has a keyframe under the playhead on any property.
    var hasAnyKeyframe: Bool {
        guard let c = inspectedClip else { return false }
        let at = offset(in: c)
        return c.transform.position.keys.contains { $0.time == at } || c.transform.scale.keys.contains { $0.time == at }
            || c.transform.rotation.keys.contains { $0.time == at } || c.transform.opacity.keys.contains { $0.time == at }
            || c.transform.crop.keys.contains { $0.time == at } || c.transform.blur?.keys.contains { $0.time == at } == true
    }

    /// Frames the selected clips into the slots of `preset`, in timeline order (top track first, then by start).
    func applyLayout(_ preset: LayoutPreset, _ options: LayoutOptions = LayoutOptions()) {
        let clips = selectedClips.filter { project.location(of: $0.id).map { project.tracks[$0.track].kind.isVisual } ?? false }
            .sorted { (project.location(of: $0.id)?.track ?? 0, $0.start) < (project.location(of: $1.id)?.track ?? 0, $1.start) }
        let slots = preset.slots(options, canvas: project.settings.canvas)
        guard !clips.isEmpty, clips.count <= slots.count else { return NSSound.beep() }
        perform(preset.title) { p in
            try p.applyLayout(preset, options, assignments: zip(slots, clips).map { ($0.name, [$1.id]) })
        }
    }

    func linkSelection() { perform("Link Clips") { _ = try $0.link(Set(self.selection)) } }
    func unlinkSelection() { perform("Unlink Clips") { try $0.unlink(Set(self.selection)) } }

    func setBlendMode(_ mode: BlendMode?) {
        updateClips("Change Blend Mode", selection) { $0.transform.blendMode = mode }
    }

    /// Easing for the keyframes at the playhead, on every animated property of the clip.
    func setEasing(_ curve: Interpolation) {
        guard let clip = inspectedClip else { return }
        let at = offset(in: clip)
        updateClips("Change Easing", [clip.id]) { c in
            c.transform.position.setInterpolation(curve, at: at)
            c.transform.scale.setInterpolation(curve, at: at)
            c.transform.rotation.setInterpolation(curve, at: at)
            c.transform.opacity.setInterpolation(curve, at: at)
            c.transform.crop.setInterpolation(curve, at: at)
            c.transform.blur?.setInterpolation(curve, at: at)
        }
    }

    /// Plays another file in place of the selected clip's media, keeping the edit.
    func replaceMedia() {
        guard let clip = inspectedClip, clip.sourceID != nil else { return NSSound.beep() }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .audio, .image]
        panel.message = "Choose the file to play in place of this clip’s media. Timing, framing and effects stay."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let source = try await MediaImport.source(for: url)
                perform("Replace Media") { _ = try $0.swapMedia(clip.id, to: source) }
            } catch { report(error, title: "Couldn’t replace the media") }
        }
    }

    // MARK: Range

    func setRange(from a: Time, to b: Time) {
        let lo = rate.snap(min(a, b)), hi = rate.snap(max(a, b))
        rangeSelection = hi - lo >= rate.frameDuration ? TimeRange(start: lo, end: hi) : nil
    }

    func addRangeMarker() {
        guard let range = rangeSelection else { return NSSound.beep() }
        let n = project.markers.count + 1
        perform("Add Range Marker") { p in
            let id = p.addMarker(at: range.start, name: "Range \(n)")
            if let i = p.markers.firstIndex(where: { $0.id == id }) { p.markers[i].duration = range.duration }
        }
    }

    func setMarkerDuration(_ id: MarkerID, _ duration: Time?) {
        perform("Change Marker") { p in
            if let i = p.markers.firstIndex(where: { $0.id == id }) { p.markers[i].duration = duration.flatMap { $0 > .zero ? $0 : nil } }
        }
    }

    // MARK: Tracks

    func renameTrack(_ id: TrackID, to name: String) {
        perform("Rename Track") { p in
            if let i = p.trackIndex(id), !name.isEmpty { p.tracks[i].name = name }
        }
    }

    func moveTrack(_ id: TrackID, by delta: Int) {
        perform("Move Track") { p in
            guard let i = p.trackIndex(id) else { return }
            try p.moveTrack(id, to: min(max(1, i + delta), p.tracks.count - 1))
        }
    }

    func removeTrack(_ id: TrackID) { perform("Remove Track") { try $0.removeTrack(id) } }

    func promptRename(track id: TrackID) {
        guard let track = project.track(id) else { return }
        let field = NSTextField(string: track.name)
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        let alert = NSAlert()
        alert.messageText = "Rename Track"
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { renameTrack(id, to: field.stringValue) }
    }

    // MARK: Multicam

    /// The multicam group the inspected clip belongs to.
    var inspectedMulticam: MulticamGroup? { inspectedClip.flatMap { project.multicam(of: $0.id) } }

    /// Cuts the program to `angle` over the selected multicam clips (or over the range, when one is set).
    func switchAngle(_ angle: String) {
        guard let group = inspectedMulticam else { return }
        let range = rangeSelection ?? inspectedClip?.range
        guard let range else { return }
        perform("Switch Angle") { _ = try $0.switchAngle(group: group.id, to: angle, range: range) }
    }

    func dissolveMulticam() {
        guard let group = inspectedMulticam else { return }
        perform("Dissolve Multicam") { try $0.dissolveMulticam(group.id) }
    }

    /// Groups the media of the selected clips (two or more) into a multicam group, synced by timecode, else by sound.
    func createMulticam() {
        let ids = Array(NSOrderedSet(array: selectedClips.compactMap(\.sourceID))) as? [SourceID] ?? []
        guard ids.count >= 2 else { return NSSound.beep() }
        let members = project.sources.filter { ids.contains($0.id) }.map {
            ["source": $0.id.description, "kind": $0.kind == .audio ? "mic" : "angle"]
        }
        guard let request = try? JSONSerialization.data(withJSONObject: members) else { return }
        let snapshot = project
        runActivity("Syncing cameras") { progress in
            let result = try await TimelineEditor.multicamProject(snapshot, members: request, progress: progress)
            self.perform("Create Multicam") { $0 = result }
        }
    }

    nonisolated static func multicamProject(
        _ project: Project, members: Data, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Project {
        var p = project
        let list = try JSONSerialization.jsonObject(with: members)
        _ = try await VideoOps.apply(
            [["op": "create_multicam", "members": list, "at": project.duration.seconds]], to: &p,
            context: VideoOps.Context(check: { path, _ in URL(filePath: path) }, progress: { f, _ in progress(f) }))
        return p
    }
}
