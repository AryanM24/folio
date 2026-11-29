@preconcurrency import AVFoundation
import FolioKit
public import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Upscale and interpolate (on this Mac first, a cloud model when asked and enabled), the AI
/// transition between two clips, and the AI edit of one clip's trimmed range.
public nonisolated extension VideoGenerate {
    private static func isImage(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true }

    private static func engine(_ a: AgentArgs) throws -> Bool {
        switch try a.string("engine") ?? "device" {
        case "device": return false
        case "cloud": return true
        default: throw a.fail("“engine” is device (default, on this Mac) or cloud (sends the file to a provider; needs Generative AI).")
        }
    }

    static func upscale(
        _ request: Data, check: @escaping VideoAgent.PathCheck, service: GenerationService = GenerationService(),
        progress: VideoAgent.Progress? = nil
    ) async throws -> Data {
        let a = try AgentArgs.parse(request)
        try a.only(["path", "scale", "engine", "model", "provider", "output_folder", "project", "place"])
        let url = try check(try a.requiredString("path"), false)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            throw a.fail("No file at \(url.path(percentEncoded: false)).")
        }
        let image = isImage(url)
        let scale = try a.double("scale", in: 1.5...8)
        let project = try a.string("project").map { try check($0, true) }
        let folder = try outputFolder(a, project: project, fallback: url.deletingLastPathComponent(), check: check)
        var out: [String: Any]
        if try engine(a) {
            let task: GenerationTask = image ? .upscaleImage : .upscaleVideo
            var r = GenerationRequest(model: try resolve(a, task: task, service: service))
            r.files[image ? "image" : "video"] = [url]
            r.scale = scale
            let result = try await service.run(
                r, into: folder, name: url.deletingPathExtension().lastPathComponent + " upscaled", progress: progress)
            out = [
                "files": result.files.map { $0.path(percentEncoded: false) }, "method": "cloud", "model": result.model,
                "sent_to": r.model.provider.title,
            ]
        } else if image {
            let file = try await DeviceUpscale.image(url, factor: scale ?? 2, into: folder)
            out = ["files": [file.path(percentEncoded: false)], "method": "on_device", "detail": DeviceUpscale.methodDescription]
        } else {
            guard scale == nil || scale == 2 else { throw a.fail("On-device video upscaling is 2×. Use engine cloud for other factors.") }
            _ = try check(url.deletingLastPathComponent().path(percentEncoded: false), true)  // the upscaler writes beside the input
            let file = try await DeviceUpscale.video(url) { progress?($0, "upscaling") }
            out = ["files": [file.path(percentEncoded: false)], "method": "on_device", "detail": DeviceUpscale.methodDescription]
        }
        if let project, let files = out["files"] as? [String] {
            out["placed"] = try await place(
                files.map { URL(filePath: $0) }, in: project, how: a.values["place"], check: check, progress: progress)
        }
        return try VideoAgent.encode(out)
    }

    static func interpolate(
        _ request: Data, check: @escaping VideoAgent.PathCheck, service: GenerationService = GenerationService(),
        progress: VideoAgent.Progress? = nil
    ) async throws -> Data {
        let a = try AgentArgs.parse(request)
        try a.only(["path", "factor", "engine", "model", "provider", "output_folder", "project", "place"])
        let url = try check(try a.requiredString("path"), false)
        let factor = try a.int("factor") ?? 2
        guard (2...FrameInterpolation.maxFactor).contains(factor) else { throw a.fail("“factor” is 2, 3 or 4 (frames per original).") }
        let project = try a.string("project").map { try check($0, true) }
        let folder = try outputFolder(a, project: project, fallback: url.deletingLastPathComponent(), check: check)
        var out: [String: Any]
        if try engine(a) {
            var r = GenerationRequest(model: try resolve(a, task: .interpolateVideo, service: service))
            r.files["video"] = [url]
            r.scale = Double(factor - 1)
            let result = try await service.run(
                r, into: folder, name: url.deletingPathExtension().lastPathComponent + " \(factor)x fps", progress: progress)
            out = [
                "files": result.files.map { $0.path(percentEncoded: false) }, "method": "cloud", "model": result.model,
                "sent_to": r.model.provider.title,
            ]
        } else {
            let file = try await FrameInterpolation.interpolate(url, factor: factor, into: folder) { progress?($0, "interpolating") }
            out = ["files": [file.path(percentEncoded: false)], "method": "on_device", "detail": FrameInterpolation.methodDescription]
        }
        if let project, let files = out["files"] as? [String] {
            out["placed"] = try await place(
                files.map { URL(filePath: $0) }, in: project, how: a.values["place"], check: check, progress: progress)
        }
        return try VideoAgent.encode(out)
    }

    // MARK: AI transition

    /// A clip made from the last frame of `left` to the first frame of `right`, laid between them
    /// (over the gap if there is one, otherwise inserted, which moves what follows).
    static func transition(
        _ request: Data, check: @escaping VideoAgent.PathCheck, service: GenerationService = GenerationService(),
        progress: VideoAgent.Progress? = nil
    ) async throws -> Data {
        let a = try AgentArgs.parse(request)
        try a.only(["project", "left_clip", "right_clip", "prompt", "duration", "aspect_ratio", "model", "provider", "output_folder"])
        let projectURL = try check(try a.requiredString("project"), true)
        let p = try VideoAgent.load(projectURL)
        let folder = try outputFolder(a, project: projectURL, fallback: nil, check: check)
        let plan = try await transitionPlan(request, p, folder: folder, check: check, service: service, progress: progress)
        return try await apply(plan, to: projectURL, check: check, progress: progress)
    }

    /// What a generation changes: the new files, the ops that place them, and what to tell the caller.
    internal struct Plan {
        var files: [URL]
        var ops: [[String: Any]]
        var info: [String: Any]
    }

    internal static func apply(
        _ plan: Plan, to project: URL, check: @escaping VideoAgent.PathCheck, progress: VideoAgent.Progress?
    ) async throws -> Data {
        let edit = try await VideoAgent.edit(
            project, ops: try JSONSerialization.data(withJSONObject: plan.ops), dryRun: false, check: check, progress: progress)
        let json = try JSONSerialization.jsonObject(with: edit) as? [String: Any] ?? [:]
        var out = plan.info
        out["files"] = plan.files.map { $0.path(percentEncoded: false) }
        out["action_id"] = json["action_id"] as Any
        out["results"] = json["results"] as Any
        return try VideoAgent.encode(out)
    }

    /// The generation for an AI transition on `p`, without changing it. The editor applies `ops` to its own copy.
    internal static func transitionPlan(
        _ request: Data, _ p: Project, folder: URL, check: VideoAgent.PathCheck, service: GenerationService, progress: VideoAgent.Progress?
    ) async throws -> Plan {
        let a = try AgentArgs.parse(request)
        guard let l = a.values["left_clip"], let rr = a.values["right_clip"] else { throw a.fail("Give “left_clip” and “right_clip”.") }
        let (leftID, rightID) = (try VideoOps.clipRef(l, in: p), try VideoOps.clipRef(rr, in: p))
        guard let left = p.clip(leftID), let right = p.clip(rightID),
            let track = p.tracks.first(where: { $0.clips.contains { $0.id == leftID } }),
            track.clips.contains(where: { $0.id == rightID }), right.start >= left.end
        else { throw a.fail("The two clips must be on one track, the left one first.") }
        let gap = (right.start - left.end).seconds

        let configured = service.settings.configuredProviders
        let model: GenerationModel
        if let id = try a.string("model") {
            model = try GenerationCatalogue.model(id, task: .imageToVideo)
        } else {
            let candidates = GenerationCatalogue.models(task: .imageToVideo, provider: try a.choice("provider", GenerationProviderID.self))
                .filter { $0.fields["last_frame"] != nil }
            guard let hit = candidates.first(where: { configured.contains($0.provider) }) ?? candidates.first else {
                throw a.fail("No model takes a last frame.")
            }
            model = hit
        }
        guard model.fields["last_frame"] != nil else {
            throw a.fail("\(model.title) can't be given a last frame; pick another model (list_models).")
        }
        var wanted = try a.double("duration") ?? (gap > 0 ? gap : 5)
        if let allowed = model.durations, !allowed.isEmpty {
            wanted = Double(allowed.first { Double($0) >= wanted } ?? allowed.last!)
        }

        let temp = FileManager.default.temporaryDirectory.appending(path: "folio-transition-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let first = try await frame(of: left, at: .zero, last: true, in: p, check: check, to: temp.appending(path: "first.png"))
        let last = try await frame(of: right, at: .zero, last: false, in: p, check: check, to: temp.appending(path: "last.png"))

        var r = GenerationRequest(model: model)
        r.prompt = try a.string("prompt") ?? "A smooth, natural transition from the first image to the second."
        r.files["first_frame"] = [first]
        r.files["last_frame"] = [last]
        r.duration = wanted
        r.aspectRatio = try a.string("aspect_ratio")
        let result = try await service.run(r, into: folder, name: "AI transition", progress: progress)
        guard let file = result.files.first else { throw FolioError("The provider returned no video.") }

        let made = try await AVURLAsset(url: file).load(.duration).seconds
        var op: [String: Any] = [
            "op": "insert", "source": file.path(percentEncoded: false), "at": left.end.seconds, "track": track.id.description,
        ]
        if gap > 0 {
            op["mode"] = "overwrite"
            op["in"] = 0
            op["out"] = min(gap, made)
        }
        return Plan(
            files: [file], ops: [op],
            info: [
                "model": result.model, "sent_to": model.provider.title, "filled_gap_s": gap, "generated_s": made,
                "note": "Two frames of your footage and the prompt were sent to \(model.provider.title).",
            ])
    }

    /// The first or last frame a clip shows, as a PNG file.
    private static func frame(
        of clip: Clip, at _: Time, last: Bool, in p: Project, check: VideoAgent.PathCheck, to url: URL
    ) async throws -> URL {
        guard let id = clip.sourceID, let source = p.source(id) else { throw FolioError("Only clips of a video or picture can be used.") }
        let offset = last ? max(.zero, clip.duration - p.frameDuration) : .zero
        let time = clip.sourceTime(atOffset: offset)?.seconds ?? 0
        let readable = try check(try VideoOps.readable(source).path(percentEncoded: false), false)  // the same path rules as any input
        let image = try await ClipFrame.file(readable, at: time)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw FolioError("Couldn't write a frame.")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw FolioError("Couldn't write a frame.") }
        return url
    }

    // MARK: AI edit

    /// Sends one clip's trimmed range through a video-to-video model with a prompt and puts the
    /// result over that range (`replace`, the default) or on a new track above (`overlay`).
    static func edit(
        _ request: Data, check: @escaping VideoAgent.PathCheck, service: GenerationService = GenerationService(),
        progress: VideoAgent.Progress? = nil
    ) async throws -> Data {
        let a = try AgentArgs.parse(request)
        try a.only(["project", "clip", "prompt", "mode", "track", "model", "provider", "output_folder", "negative_prompt"])
        let projectURL = try check(try a.requiredString("project"), true)
        let p = try VideoAgent.load(projectURL)
        let folder = try outputFolder(a, project: projectURL, fallback: nil, check: check)
        let plan = try await editPlan(request, p, folder: folder, check: check, service: service, progress: progress)
        return try await apply(plan, to: projectURL, check: check, progress: progress)
    }

    /// The generation for an AI edit of one clip on `p`, without changing it.
    internal static func editPlan(
        _ request: Data, _ p: Project, folder: URL, check: VideoAgent.PathCheck, service: GenerationService, progress: VideoAgent.Progress?
    ) async throws -> Plan {
        let a = try AgentArgs.parse(request)
        let id = try VideoOps.clipRef(a.values["clip"] as Any, in: p)
        guard let clip = p.clip(id), clip.content.usesSourceTime, let sourceID = clip.sourceID, let source = p.source(sourceID),
            source.kind == .video,
            let track = p.tracks.first(where: { $0.clips.contains { $0.id == id } })
        else { throw a.fail("AI edit needs a video clip.") }
        guard clip.sourceDuration.seconds <= 30 else { throw a.fail("AI edit works on short clips (up to 30 s). Split the clip first.") }
        let mode = try a.string("mode") ?? "replace"
        guard ["replace", "overlay"].contains(mode) else { throw a.fail("“mode” is replace or overlay.") }

        let temp = FileManager.default.temporaryDirectory.appending(path: "folio-aiedit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let slice = temp.appending(path: "range.mp4")
        let asset = AVURLAsset(url: try check(try VideoOps.readable(source).path(percentEncoded: false), false))
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else {
            throw FolioError("Couldn't cut the clip's range.")
        }
        session.timeRange = clip.sourceRange.cmTimeRange
        try await session.export(to: slice, as: .mp4)

        var r = GenerationRequest(model: try resolve(a, task: .videoToVideo, service: service))
        r.prompt = try a.requiredString("prompt")
        r.negativePrompt = try a.string("negative_prompt")
        r.files["video"] = [slice]
        let result = try await service.run(r, into: folder, name: "AI edit", progress: progress)
        guard let file = result.files.first else { throw FolioError("The provider returned no video.") }
        let made = try await AVURLAsset(url: file).load(.duration).seconds

        var ops: [[String: Any]] = []
        var target = track.id.description
        if mode == "overlay" {
            if let named = try a.string("track") {
                target = named
            } else {
                ops.append(["op": "add_track", "kind": "video", "name": "AI Edit"])
                target = "AI Edit"
            }
        } else if source.hasAudio {
            ops.append(["op": "detach_audio", "clip": id.description])  // the original sound stays; the new picture has none
        }
        ops.append([
            "op": "insert", "source": file.path(percentEncoded: false), "at": clip.start.seconds, "track": target, "mode": "overwrite",
            "in": 0, "out": min(made, clip.duration.seconds),
        ])
        return Plan(
            files: [file], ops: ops,
            info: [
                "model": result.model, "sent_to": r.model.provider.title, "mode": mode, "generated_s": made,
                "note": "The clip's range and the prompt were sent to \(r.model.provider.title).",
            ])
    }
}
