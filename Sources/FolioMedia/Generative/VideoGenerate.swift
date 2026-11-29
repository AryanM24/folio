@preconcurrency import AVFoundation
import FolioKit
public import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The generation tools for agents: `list_models`, image, video and audio generation, cloud or
/// on-device upscaling and frame interpolation, and the AI transition and AI edit that build on
/// them. Requests and results are JSON (`Data`), like `VideoAgent`; results land in a project's
/// `Generated` folder (or the folder named) and can be put in the media bin or on the timeline.
///
/// Nothing here touches the network unless Generative AI is on and the provider has a key, and
/// the answer always says which provider received what.
public nonisolated enum VideoGenerate {
    public enum Kind: String, Sendable { case image, video, audio }

    // MARK: Models

    /// The catalogue, with whether cloud generation is switched on and which providers have keys.
    public static func listModels(_ request: Data, settings: GenerativeSettings = .shared) throws -> Data {
        let a = try AgentArgs.parse(request)
        try a.only(["task", "provider", "kind"])
        let task = try a.choice("task", GenerationTask.self)
        let provider = try a.choice("provider", GenerationProviderID.self)
        let kind = try a.string("kind")
        let models = GenerationCatalogue.models(task: task, provider: provider).filter { kind == nil || $0.task.output.hasPrefix(kind!) }
        let configured = settings.configuredProviders
        return try VideoAgent.encode([
            "generative_ai_enabled": settings.isEnabled, "providers_with_keys": configured.map(\.rawValue).sorted(),
            "privacy": GenerativeSettings.disclosure,
            "on_device": [
                "upscale_media": DeviceUpscale.methodDescription + " (pictures too)",
                "interpolate_frames": FrameInterpolation.methodDescription,
                "reframe": "Follows the subject with Vision (faces, then people, then saliency); op reframe in folio_video_edit",
            ],
            "models": models.map { modelJSON($0, ready: settings.isEnabled && configured.contains($0.provider)) },
        ])
    }

    static func modelJSON(_ m: GenerationModel, ready: Bool) -> [String: Any] {
        var o: [String: Any] = [
            "id": m.id, "provider": m.provider.rawValue, "title": m.title, "task": m.task.rawValue, "inputs": m.inputs,
            "required": m.required, "outputs": [m.task.output], "ready": ready,
        ]
        if let d = m.durations { o["durations_s"] = d }
        if let a = m.aspects { o["aspect_ratios"] = a }
        if let n = m.notes { o["notes"] = n }
        return o
    }

    // MARK: Generate

    public static func generate(
        _ kind: Kind, request: Data, check: @escaping VideoAgent.PathCheck, service: GenerationService = GenerationService(),
        progress: VideoAgent.Progress? = nil
    ) async throws -> Data {
        let a = try AgentArgs.parse(request)
        try a.only(common.union(["negative_prompt", "text", "voice", "language", "name", "mode"]))
        if kind == .audio, try a.string("mode") == "voices" {
            return try VideoAgent.encode(["voices": try await service.voices(), "sent_to": "ElevenLabs"])
        }
        let task = try self.task(kind, a)
        let model = try resolve(a, task: task, service: service)
        var r = GenerationRequest(model: model)
        r.prompt = try a.string("prompt")
        r.negativePrompt = try a.string("negative_prompt")
        r.text = try a.string("text")
        r.voice = try a.string("voice")
        r.language = try a.string("language")
        r.duration = try a.double("duration")
        r.aspectRatio = try a.string("aspect_ratio")
        r.seed = try a.int("seed")
        for input in ["image", "first_frame", "last_frame", "video", "audio"] {
            if let path = try a.string(input) { r.files[input] = [try check(path, false)] }
        }
        if let list = try a.array("reference") {
            r.files["reference"] = try list.map {
                guard let s = $0 as? String else { throw a.fail("“reference” must be a list of paths.") }
                return try check(s, false)
            }
        }
        if let list = try a.array("samples") {
            r.files["audio"] = (r.files["audio"] ?? []) + (try list.map { try check(($0 as? String) ?? "", false) })
        }
        return try await run(r, a, check: check, service: service, progress: progress, label: (r.prompt ?? r.text ?? model.title))
    }

    static let common: Set<String> = [
        "project", "output_folder", "place", "model", "provider", "prompt", "image", "first_frame", "last_frame", "reference", "video",
        "audio",
        "duration", "aspect_ratio", "seed", "samples",
    ]

    static func task(_ kind: Kind, _ a: AgentArgs) throws -> GenerationTask {
        let mode = try a.string("mode")
        switch kind {
        case .image:
            guard mode == nil || ["text_to_image", "image_to_image"].contains(mode!) else {
                throw a.fail("“mode” is text_to_image or image_to_image.")
            }
            return mode.flatMap(GenerationTask.init(rawValue:)) ?? (a.has("image") || a.has("reference") ? .imageToImage : .textToImage)
        case .video:
            let allowed: [GenerationTask] = [.textToVideo, .imageToVideo, .referenceToVideo, .videoToVideo, .lipSync]
            if let mode {
                guard let t = GenerationTask(rawValue: mode), allowed.contains(t) else {
                    throw a.fail("“mode” is \(allowed.map(\.rawValue).joined(separator: ", ")).")
                }
                return t
            }
            if a.has("video") { return a.has("audio") ? .lipSync : .videoToVideo }
            if a.has("reference") { return .referenceToVideo }
            return a.has("image") || a.has("first_frame") ? .imageToVideo : .textToVideo
        case .audio:
            let modes: [String: GenerationTask] = [
                "tts": .textToSpeech, "clone_voice": .voiceClone, "music": .music, "sfx": .soundEffect, "dub": .dubbing,
                "voice_changer": .voiceChanger, "isolate": .voiceIsolation,
            ]
            guard let mode, let t = modes[mode] else { throw a.fail("“mode” is \(modes.keys.sorted().joined(separator: ", ")) or voices.") }
            return t
        }
    }

    static func resolve(_ a: AgentArgs, task: GenerationTask, service: GenerationService) throws -> GenerationModel {
        if let id = try a.string("model") {
            let m = try GenerationCatalogue.model(id, task: task)
            return m
        }
        return try GenerationCatalogue.defaultModel(
            for: task, provider: try a.choice("provider", GenerationProviderID.self), configured: service.settings.configuredProviders)
    }

    /// Runs the job, saves into the output folder and places the files.
    static func run(
        _ r: GenerationRequest, _ a: AgentArgs, check: @escaping VideoAgent.PathCheck, service: GenerationService,
        progress: VideoAgent.Progress?, label: String
    ) async throws -> Data {
        let project = try a.string("project").map { try check($0, true) }
        let folder = try outputFolder(a, project: project, fallback: r.files.values.first?.first?.deletingLastPathComponent(), check: check)
        let result = try await service.run(r, into: folder, name: label, progress: progress)
        var out: [String: Any] = [
            "files": result.files.map { $0.path(percentEncoded: false) }, "model": result.model,
            "sent_to": r.model.provider.title,
        ]
        if let voice = result.voiceID { out["voice_id"] = voice }
        if let project, !result.files.isEmpty {
            out["placed"] = try await place(result.files, in: project, how: a.values["place"], check: check, progress: progress)
        }
        return try VideoAgent.encode(out)
    }

    static func outputFolder(_ a: AgentArgs, project: URL?, fallback: URL?, check: VideoAgent.PathCheck) throws -> URL {
        if let path = try a.string("output_folder") { return try check(path, true) }
        if let project {
            return try check(project.deletingLastPathComponent().appending(path: "Generated").path(percentEncoded: false), true)
        }
        if let fallback { return try check(fallback.path(percentEncoded: false), true) }
        throw a.fail("Say where to save: “output_folder”, or a “project” (results go in its Generated folder).")
    }

    /// `place`: "bin" (default; add to the project's media), "append" (end of a track), or
    /// {at, track?} (insert at a time). Returns the edit's summary.
    static func place(
        _ files: [URL], in project: URL, how: Any?, check: @escaping VideoAgent.PathCheck, progress: VideoAgent.Progress?
    ) async throws -> [String: Any] {
        var ops: [[String: Any]] = []
        for file in files {
            let path = file.path(percentEncoded: false)
            switch how {
            case nil, is NSNull: ops.append(["op": "add_source", "path": path])
            case let s as String where s == "bin": ops.append(["op": "add_source", "path": path])
            case let s as String where s == "append": ops.append(["op": "append", "source": path])
            case let o as [String: Any]:
                var op: [String: Any] = ["op": "insert", "source": path, "at": (o["at"] as? NSNumber)?.doubleValue ?? 0]
                if let t = o["track"] { op["track"] = t }
                if let mode = o["mode"] { op["mode"] = mode }
                ops.append(op)
            default: throw FolioError("“place” is \"bin\", \"append\" or {\"at\": seconds, \"track\"?: …}.")
            }
        }
        let data = try await VideoAgent.edit(
            project, ops: try JSONSerialization.data(withJSONObject: ops), dryRun: false, check: check, progress: progress)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        return ["action_id": json["action_id"] as Any, "results": json["results"] as Any]
    }
}
