import FolioConvert
import FolioKit
public import Foundation

public nonisolated enum GenerationTask: String, Codable, CaseIterable, Sendable {
    case textToImage = "text_to_image"
    case imageToImage = "image_to_image"
    case textToVideo = "text_to_video"
    case imageToVideo = "image_to_video"
    case referenceToVideo = "reference_to_video"
    case videoToVideo = "video_to_video"
    case lipSync = "lip_sync"
    case textToSpeech = "text_to_speech"
    case voiceClone = "voice_clone"
    case music
    case soundEffect = "sound_effect"
    case dubbing
    case voiceChanger = "voice_changer"
    case voiceIsolation = "voice_isolation"
    case upscaleImage = "upscale_image"
    case upscaleVideo = "upscale_video"
    case interpolateVideo = "interpolate_video"

    /// What the task makes: `image`, `video`, `audio`, or `voice` (a voice id, no file).
    public var output: String {
        switch self {
        case .textToImage, .imageToImage, .upscaleImage: "image"
        case .textToVideo, .imageToVideo, .referenceToVideo, .videoToVideo, .lipSync, .upscaleVideo, .interpolateVideo: "video"
        case .textToSpeech, .music, .soundEffect, .voiceChanger, .voiceIsolation: "audio"
        case .dubbing: "video_or_audio"
        case .voiceClone: "voice"
        }
    }
}

/// One model a provider offers, and how Folio's input names map onto its parameters.
/// Inputs: prompt, negative_prompt, text, image, first_frame, last_frame, reference (a list), video,
/// audio, voice, language, duration, aspect_ratio, seed, scale.
public nonisolated struct GenerationModel: Sendable, Equatable {
    public enum DurationFormat: Sendable { case integer, string, seconds }

    public let provider: GenerationProviderID
    /// The provider's own id.
    public let model: String
    public let task: GenerationTask
    public let title: String
    public let inputs: [String]
    public let required: [String]
    /// Folio input → the provider's parameter name.
    public let fields: [String: String]
    /// Inputs sent as a list even when there is one.
    public var lists: Set<String> = []
    var fixed: [String: JSONValue] = [:]
    public var durations: [Int]?
    public var durationFormat = DurationFormat.integer
    public var aspects: [String]?
    /// Provider spelling of an aspect ratio, where it isn't "16:9".
    public var aspectMap: [String: String]?
    public var notes: String?

    /// What an agent passes as `model`: `provider:model`.
    public var id: String { "\(provider.rawValue):\(model)" }
}

public nonisolated enum GenerationCatalogue {
    /// The task's models, in the order they're tried when none is named.
    public static func models(task: GenerationTask? = nil, provider: GenerationProviderID? = nil) -> [GenerationModel] {
        all.filter { (task == nil || $0.task == task) && (provider == nil || $0.provider == provider) }
    }

    /// `id` is `provider:model`; a few models serve two tasks (text and image to video), so `task` picks.
    public static func model(_ id: String, task: GenerationTask? = nil) throws -> GenerationModel {
        guard let hit = all.first(where: { $0.id == id && (task == nil || $0.task == task) }) else {
            throw FolioError("No model “\(id)”. Run list_models for the ids (provider:model).")
        }
        return hit
    }

    /// The model for `task` when none is named: the first whose provider has a key.
    public static func defaultModel(
        for task: GenerationTask, provider: GenerationProviderID?, configured: [GenerationProviderID]
    ) throws
        -> GenerationModel
    {
        let candidates = models(task: task, provider: provider)
        guard !candidates.isEmpty else { throw FolioError("No \(provider?.title ?? "provider") model does \(task.rawValue).") }
        return candidates.first { configured.contains($0.provider) } ?? candidates[0]
    }

    private static func m(
        _ provider: GenerationProviderID, _ model: String, _ task: GenerationTask, _ title: String, fields: [String: String],
        required: [String], lists: Set<String> = [], fixed: [String: JSONValue] = [:], durations: [Int]? = nil,
        format: GenerationModel.DurationFormat = .integer, aspects: [String]? = nil, map: [String: String]? = nil, notes: String? = nil
    ) -> GenerationModel {
        var out = GenerationModel(
            provider: provider, model: model, task: task, title: title, inputs: fields.keys.sorted(), required: required, fields: fields)
        out.lists = lists
        out.fixed = fixed
        out.durations = durations
        out.durationFormat = format
        out.aspects = aspects
        out.aspectMap = map
        out.notes = notes
        return out
    }

    private static let flux = [
        "1:1": "square_hd", "16:9": "landscape_16_9", "9:16": "portrait_16_9", "4:3": "landscape_4_3", "3:4": "portrait_4_3",
    ]
    private static let videoRatios = ["16:9", "9:16", "1:1"]
    private static let imageRatios = ["1:1", "16:9", "9:16", "4:3", "3:4", "3:2", "2:3", "21:9"]

    // Model ids and parameter names were read from each provider's public API page. Providers retire
    // models; a retired id fails with the provider's own message.
    public static let all: [GenerationModel] = [
        m(
            .fal, "fal-ai/flux/schnell", .textToImage, "FLUX.1 schnell (fast images)",
            fields: ["prompt": "prompt", "aspect_ratio": "image_size", "seed": "seed"], required: ["prompt"],
            aspects: Array(flux.keys.sorted()), map: flux),
        m(
            .fal, "fal-ai/nano-banana/edit", .imageToImage, "Nano Banana edit (edit images from a prompt)",
            fields: ["prompt": "prompt", "image": "image_urls", "reference": "image_urls", "aspect_ratio": "aspect_ratio", "seed": "seed"],
            required: ["prompt", "image"], lists: ["image", "reference"], aspects: imageRatios,
            notes: "image and reference both go to the model's image list (image first)."),
        m(
            .fal, "fal-ai/kling-video/v2.5-turbo/pro/text-to-video", .textToVideo, "Kling 2.5 Turbo Pro (text to video)",
            fields: ["prompt": "prompt", "negative_prompt": "negative_prompt", "duration": "duration", "aspect_ratio": "aspect_ratio"],
            required: ["prompt"], durations: [5, 10], format: .string, aspects: videoRatios),
        m(
            .fal, "fal-ai/kling-video/v2.5-turbo/pro/image-to-video", .imageToVideo,
            "Kling 2.5 Turbo Pro (image to video, optional last frame)",
            fields: [
                "prompt": "prompt", "negative_prompt": "negative_prompt", "duration": "duration", "image": "image_url",
                "first_frame": "image_url", "last_frame": "tail_image_url",
            ],
            required: ["prompt", "first_frame"], durations: [5, 10], format: .string,
            notes: "Use first_frame (or image) for the start; last_frame is optional. The shape follows the first frame."),
        m(
            .fal, "fal-ai/veo3.1/fast/image-to-video", .imageToVideo, "Veo 3.1 Fast (image to video, with sound)",
            fields: [
                "prompt": "prompt", "image": "image_url", "first_frame": "image_url", "duration": "duration",
                "aspect_ratio": "aspect_ratio", "seed": "seed", "negative_prompt": "negative_prompt",
            ],
            required: ["prompt", "first_frame"], durations: [4, 6, 8], format: .seconds, aspects: ["16:9", "9:16"],
            notes: "No last-frame input. Makes its own soundtrack."),
        m(
            .fal, "fal-ai/vidu/q1/reference-to-video", .referenceToVideo, "Vidu Q1 (reference images to video)",
            fields: ["prompt": "prompt", "reference": "reference_image_urls", "aspect_ratio": "aspect_ratio", "seed": "seed"],
            required: ["prompt", "reference"], lists: ["reference"], aspects: videoRatios, notes: "Up to 7 reference images."),
        m(
            .fal, "fal-ai/wan/v2.2-a14b/video-to-video", .videoToVideo, "Wan 2.2 (restyle or edit a video from a prompt)",
            fields: [
                "prompt": "prompt", "video": "video_url", "negative_prompt": "negative_prompt", "aspect_ratio": "aspect_ratio",
                "seed": "seed",
            ],
            required: ["prompt", "video"], aspects: ["auto"] + videoRatios,
            notes: "Works on short clips (about 5 s). fal has announced this model's retirement for January 2027."),
        m(
            .fal, "fal-ai/sync-lipsync/v2", .lipSync, "sync lipsync 2 (match a video's mouth to new speech)",
            fields: ["video": "video_url", "audio": "audio_url"], required: ["video", "audio"]),
        m(
            .fal, "fal-ai/esrgan", .upscaleImage, "Real-ESRGAN (upscale an image)", fields: ["image": "image_url", "scale": "scale"],
            required: ["image"]),
        m(
            .fal, "fal-ai/topaz/upscale/video", .upscaleVideo, "Topaz video upscale",
            fields: ["video": "video_url", "scale": "upscale_factor"],
            required: ["video"]),
        m(
            .fal, "fal-ai/film/video", .interpolateVideo, "FILM (interpolate frames for smoother motion)",
            fields: ["video": "video_url", "scale": "num_frames"], required: ["video"],
            notes: "scale is the number of frames to add between each pair (1 doubles the frame rate)."),
        m(
            .replicate, "black-forest-labs/flux-schnell", .textToImage, "FLUX.1 schnell (fast images)",
            fields: ["prompt": "prompt", "aspect_ratio": "aspect_ratio", "seed": "seed"], required: ["prompt"], aspects: imageRatios),
        m(
            .replicate, "bytedance/seedance-1-pro", .textToVideo, "Seedance 1 Pro (text to video)",
            fields: ["prompt": "prompt", "duration": "duration", "aspect_ratio": "aspect_ratio", "seed": "seed"], required: ["prompt"],
            durations: [5, 10], aspects: ["16:9", "9:16", "1:1", "4:3", "3:4"]),
        m(
            .replicate, "bytedance/seedance-1-pro", .imageToVideo, "Seedance 1 Pro (image to video, optional last frame)",
            fields: [
                "prompt": "prompt", "image": "image", "first_frame": "image", "last_frame": "last_frame_image", "duration": "duration",
                "seed": "seed",
            ],
            required: ["prompt", "first_frame"], durations: [5, 10]),
        m(
            .replicate, "luma/modify-video", .videoToVideo, "Luma Modify Video (edit a video from a prompt)",
            fields: ["prompt": "prompt", "video": "video"], required: ["prompt", "video"],
            notes: "Parameter names not re-checked against Replicate's schema page; if a run is refused, the provider's message says why."),
        m(
            .replicate, "bytedance/latentsync", .lipSync, "LatentSync (match a video's mouth to new speech)",
            fields: ["video": "video", "audio": "audio"], required: ["video", "audio"],
            notes: "Parameter names not re-checked against Replicate's schema page."),
        m(
            .replicate, "nightmareai/real-esrgan", .upscaleImage, "Real-ESRGAN (upscale an image)",
            fields: ["image": "image", "scale": "scale"],
            required: ["image"]),
        m(
            .elevenlabs, "eleven_multilingual_v2", .textToSpeech, "ElevenLabs text to speech", fields: ["text": "text", "voice": "voice"],
            required: ["text", "voice"], notes: "voice is a voice id (list them with generate_audio mode voices)."),
        m(
            .elevenlabs, "voices/add", .voiceClone, "ElevenLabs voice clone (from audio samples)",
            fields: ["audio": "files", "prompt": "name"],
            required: ["audio", "prompt"], lists: ["audio"], notes: "prompt is the new voice's name. Returns a voice id, not a file."),
        m(
            .elevenlabs, "music_v1", .music, "ElevenLabs music", fields: ["prompt": "prompt", "duration": "music_length_ms"],
            required: ["prompt"],
            notes: "duration 3 to 300 seconds."),
        m(
            .elevenlabs, "sound-generation", .soundEffect, "ElevenLabs sound effects",
            fields: ["prompt": "text", "duration": "duration_seconds"],
            required: ["prompt"], notes: "duration 0.5 to 30 seconds."),
        m(
            .elevenlabs, "dubbing", .dubbing, "ElevenLabs dubbing (a video or audio file into another language)",
            fields: ["video": "file", "audio": "file", "language": "target_lang"], required: ["language"],
            notes: "Give video or audio. language is the target, such as es or de. Returns the dubbed file of the same kind."),
        m(
            .elevenlabs, "eleven_multilingual_sts_v2", .voiceChanger, "ElevenLabs voice changer (speak it in another voice)",
            fields: ["audio": "audio", "voice": "voice"], required: ["audio", "voice"]),
        m(
            .elevenlabs, "audio-isolation", .voiceIsolation, "ElevenLabs voice isolation (remove noise and music)",
            fields: ["audio": "audio"],
            required: ["audio"]),
    ]
}
