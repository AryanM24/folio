import AppKit
import FolioKit
import Foundation

/// Reframe, upscale, interpolate, and the generative commands (AI transition, AI edit). Reframe,
/// upscale and interpolate run on this Mac; the generative ones send to a provider the person has
/// switched on in Settings › Generative AI, and say so first.
extension TimelineEditor {
    /// Where results go: a `Generated` folder beside the project, or in Movies for an unsaved one.
    var generatedFolder: URL {
        fileURL?.deletingLastPathComponent().appending(path: "Generated", directoryHint: .isDirectory)
            ?? URL.moviesDirectory.appending(path: "Folio Generated", directoryHint: .isDirectory)
    }

    nonisolated static func apply(_ ops: Data, to project: Project, progress: @escaping @Sendable (Double) -> Void) async throws -> Project
    {
        var p = project
        _ = try await VideoOps.apply(
            try JSONSerialization.jsonObject(with: ops) as? [[String: Any]] ?? [], to: &p,
            context: VideoOps.Context(check: { path, _ in URL(filePath: path) }, progress: { f, _ in progress(f) }))
        return p
    }

    // MARK: On this Mac

    /// Crops the selected clips (or the primary storyline) to `aspect`, following the subject.
    func reframe(to aspect: String?, subject: String = "auto") {
        let ids = toolClips(video: true).map(\.clip.id.description)
        guard !ids.isEmpty else { return NSSound.beep() }
        var op: [String: Any] = ["op": "reframe", "clips": ids, "subject": subject]
        if let aspect { op["aspect"] = aspect }
        guard let opData = try? JSONSerialization.data(withJSONObject: [op]) else { return }
        let snapshot = project
        runActivity("Reframing") { progress in
            let result = try await Self.apply(opData, to: snapshot, progress: progress)
            self.perform("Reframe") { $0 = result }
        }
    }

    func upscaleSelection() {
        guard let first = toolFiles(video: true).first else { return NSSound.beep() }
        runActivity("Upscaling") { progress in
            let file = try await DeviceUpscale.video(first.url, progress: progress)
            await self.importMedia([file], append: false)
        }
    }

    func interpolateSelection(factor: Int) {
        guard let first = toolFiles(video: true).first else { return NSSound.beep() }
        runActivity("Adding frames") { progress in
            let file = try await FrameInterpolation.interpolate(
                first.url, factor: factor, into: first.url.deletingLastPathComponent(), progress: progress)
            await self.importMedia([file], append: false)
        }
    }

    // MARK: Cloud

    /// Why a cloud command can't run yet, or `nil` when it can.
    var generativeBlocker: String? {
        let settings = GenerativeSettings.shared
        if !settings.isEnabled {
            return "Generative AI is off. Turn it on in Settings › Generative AI to send prompts and media to a provider."
        }
        return settings.configuredProviders.isEmpty ? "Add a fal.ai or Replicate API key in Settings › Generative AI." : nil
    }

    /// Makes a clip from the last frame of the first selected clip to the first frame of the second.
    func aiTransition(prompt: String) {
        let clips = selectedClips.sorted { $0.start < $1.start }
        guard clips.count == 2 else { return report(FolioError("Select the two clips to join."), title: "AI transition") }
        let args = try? JSONSerialization.data(
            withJSONObject: ["left_clip": clips[0].id.description, "right_clip": clips[1].id.description, "prompt": prompt].filter {
                !$0.value.isEmpty
            })
        guard let args else { return }
        cloud("AI transition", name: "AI Transition") { snapshot, folder, progress in
            try await VideoGenerate.transitionPlan(
                args, snapshot, folder: folder, check: { path, _ in URL(filePath: path) }, service: GenerationService(),
                progress: { f, _ in progress(f) })
        }
    }

    /// Sends the selected clip's trimmed range through a video-to-video model.
    func aiEdit(prompt: String, overlay: Bool) {
        guard let clip = selectedClips.first, selectedClips.count == 1 else {
            return report(FolioError("Select one clip."), title: "AI edit")
        }
        guard
            let args = try? JSONSerialization.data(withJSONObject: [
                "clip": clip.id.description, "prompt": prompt, "mode": overlay ? "overlay" : "replace",
            ])
        else { return }
        cloud("AI edit", name: "AI Edit") { snapshot, folder, progress in
            try await VideoGenerate.editPlan(
                args, snapshot, folder: folder, check: { path, _ in URL(filePath: path) }, service: GenerationService(),
                progress: { f, _ in progress(f) })
        }
    }

    private func cloud(
        _ title: String, name: String,
        _ plan: @escaping (Project, URL, @escaping @Sendable (Double) -> Void) async throws -> VideoGenerate.Plan
    ) {
        if let blocker = generativeBlocker { return report(FolioError(blocker), title: title) }
        let (snapshot, folder) = (project, generatedFolder)
        runActivity(title) { progress in
            let made = try await plan(snapshot, folder, progress)
            let result = try await Self.apply(try JSONSerialization.data(withJSONObject: made.ops), to: self.project, progress: { _ in })
            self.perform(name) { $0 = result }
        }
    }

    /// Runs one generation from the sheet and adds the result to the media bin.
    func generate(_ request: GenerationRequest, label: String) {
        if let blocker = generativeBlocker { return report(FolioError(blocker), title: "Generate") }
        let folder = generatedFolder
        runActivity("Generating") { progress in
            let result = try await GenerationService().run(request, into: folder, name: label) { f, _ in progress(f) }
            await self.importMedia(result.files, append: false)
        }
    }
}
