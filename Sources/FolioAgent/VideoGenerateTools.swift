import FolioConvert
import FolioKit
import FolioMedia
import Foundation

/// Generative tools for the video editor: list models, make images, video and audio, upscale,
/// interpolate frames, AI transition and AI edit. Appended to `VideoTools.all`, so they're also in
/// folio_batch, folio_script and `folio video`. Everything cloud-based is off until the person turns
/// on Settings › Generative AI and adds their own key; see docs/AGENTS.md › Generative AI (opt-in).
public nonisolated enum VideoGenerateTools {
    public static let all: [MCPTool] = [listModels, generateImage, generateVideo, generateAudio, upscale, interpolate, transition, aiEdit]

    private static let privacy =
        " CLOUD: sends the prompt and any files named to the provider shown in the result's sent_to (fal.ai, Replicate or ElevenLabs), with the person's own key; fails without sending anything while Settings › Generative AI is off."
    private static let placing =
        "project? (a .folio-video; results go in its Generated folder), output_folder? (a folder to save in), place? \"bin\" (default with project), \"append\" or {at, track?} to put the result on the timeline."

    private static func run(
        _ args: Arguments, _ context: ToolContext, text: String,
        _ body: @escaping (Data, @escaping VideoAgent.PathCheck, @escaping VideoAgent.Progress) async throws -> Data
    ) async -> ToolOutput {
        await VideoTools.output {
            let json = try await body(try VideoTools.request(args, dropping: []), VideoTools.checker(context.policy)) {
                context.progress?($0, $1)
            }
            return (json, text, nil)
        }
    }

    private static let mediaProps: [String: JSONValue] = [
        "project": ["type": "string"], "output_folder": ["type": "string"],
        "place": ["description": "bin | append | {at: seconds, track?: name}"],
        "model": [
            "type": "string", "description": "provider:model from folio_video_list_models; default is the first ready model for the task",
        ],
        "provider": ["type": "string", "enum": ["fal", "replicate", "elevenlabs"]],
        "prompt": ["type": "string"], "negative_prompt": ["type": "string"],
        "duration": ["type": "number", "description": "seconds; models accept fixed lengths (list_models durations_s)"],
        "aspect_ratio": ["type": "string"], "seed": ["type": "integer"],
    ]

    private static func properties(_ extra: [String: JSONValue]) -> JSONValue { .object(mediaProps.merging(extra) { $1 }) }

    // MARK: list_models

    static let listModels = MCPTool(
        name: "folio_video_list_models",
        definition: MCPTools.definition(
            "folio_video_list_models", title: "List generative models",
            description:
                "The cloud models Folio can call with the person's own keys, and what runs on this Mac. Each model has an id (provider:model, for the model argument), task (text_to_image, image_to_image, text_to_video, image_to_video, reference_to_video, video_to_video, lip_sync, text_to_speech, voice_clone, music, sound_effect, dubbing, voice_changer, voice_isolation, upscale_image, upscale_video, interpolate_video), the inputs it takes (prompt, image, first_frame, last_frame, reference, video, audio, text, voice, language, duration, aspect_ratio, seed, scale), which are required, the output, notes, and ready (Generative AI is on and the provider has a key). Also says whether Generative AI is enabled. Makes no request. Folio lists no prices; check the provider's.",
            input: VideoTools.schema(
                [
                    "task": ["type": "string"], "provider": ["type": "string", "enum": ["fal", "replicate", "elevenlabs"]],
                    "kind": ["type": "string", "enum": ["image", "video", "audio"]],
                ],
                required: []),
            output: VideoTools.anyObject, readOnly: true, idempotent: true)
    ) { args, context in
        await VideoTools.output {
            (try VideoGenerate.listModels(try VideoTools.request(args, dropping: [])), "Models listed", nil)
        }
    }

    // MARK: generate_*

    static let generateImage = MCPTool(
        name: "folio_video_generate_image",
        definition: MCPTools.definition(
            "folio_video_generate_image", title: "Generate an image",
            description:
                "Make a picture from a prompt (text_to_image), or edit and restyle pictures from a prompt (image_to_image: give image, and reference for more pictures). Arguments: prompt, image?, reference? (list of paths), model?, provider?, aspect_ratio?, seed?, "
                + placing + " Returns files, model, sent_to and what was placed." + privacy,
            input: VideoTools.schema(
                properties(["image": ["type": "string"], "reference": ["type": "array", "items": ["type": "string"]]]), required: ["prompt"]
            ),
            output: VideoTools.anyObject, readOnly: false, idempotent: false)
    ) { args, context in
        await run(args, context, text: "Generated image") { data, check, progress in
            try await VideoGenerate.generate(.image, request: data, check: check, progress: progress)
        }
    }

    static let generateVideo = MCPTool(
        name: "folio_video_generate_video",
        definition: MCPTools.definition(
            "folio_video_generate_video", title: "Generate a video",
            description:
                "Make a clip. mode (inferred from the inputs when omitted): text_to_video (prompt), image_to_video (first_frame or image, optional last_frame, prompt), reference_to_video (reference: list of images, prompt), video_to_video (video, prompt: restyle or edit), lip_sync (video and audio: the mouth follows the new speech). Arguments: prompt, model?, provider?, duration?, aspect_ratio?, "
                + placing
                + " Clips take minutes: progress is reported and cancelling cancels the provider job. Returns files, model, sent_to and what was placed. Check models with folio_video_list_models first (not every model takes a last frame)."
                + privacy,
            input: VideoTools.schema(
                properties([
                    "mode": [
                        "type": "string", "enum": ["text_to_video", "image_to_video", "reference_to_video", "video_to_video", "lip_sync"],
                    ],
                    "image": ["type": "string"], "first_frame": ["type": "string"], "last_frame": ["type": "string"],
                    "video": ["type": "string"],
                    "audio": ["type": "string"], "reference": ["type": "array", "items": ["type": "string"]],
                ]), required: []),
            output: VideoTools.anyObject, readOnly: false, idempotent: false)
    ) { args, context in
        await run(args, context, text: "Generated video") { data, check, progress in
            try await VideoGenerate.generate(.video, request: data, check: check, progress: progress)
        }
    }

    static let generateAudio = MCPTool(
        name: "folio_video_generate_audio",
        definition: MCPTools.definition(
            "folio_video_generate_audio", title: "Generate or change audio",
            description:
                "ElevenLabs audio. mode: tts (text, voice id), clone_voice (samples: audio paths, prompt: the new voice's name; returns voice_id, no file), music (prompt, duration 3-300 s), sfx (prompt, duration 0.5-30 s), dub (video or audio, language: the target such as es; returns the dubbed file), voice_changer (audio, voice), isolate (audio: strips noise and music), voices (lists the account's voice ids). Arguments: model?, "
                + placing + " Returns files, model, sent_to and what was placed. Voice cloning needs the speaker's consent." + privacy,
            input: VideoTools.schema(
                properties([
                    "mode": [
                        "type": "string", "enum": ["tts", "clone_voice", "music", "sfx", "dub", "voice_changer", "isolate", "voices"],
                    ],
                    "text": ["type": "string"], "voice": ["type": "string"], "language": ["type": "string"], "audio": ["type": "string"],
                    "video": ["type": "string"], "samples": ["type": "array", "items": ["type": "string"]],
                ]), required: ["mode"]),
            output: VideoTools.anyObject, readOnly: false, idempotent: false)
    ) { args, context in
        await run(args, context, text: "Generated audio") { data, check, progress in
            try await VideoGenerate.generate(.audio, request: data, check: check, progress: progress)
        }
    }

    // MARK: upscale, interpolate

    static let upscale = MCPTool(
        name: "folio_video_upscale_media",
        definition: MCPTools.definition(
            "folio_video_upscale_media", title: "Upscale an image or video",
            description:
                "Make a picture or video sharper at a larger size. engine device (default): on this Mac, nothing is sent; pictures 1.5-4x (Apple's super-resolution model at 2x where macOS has it, otherwise Lanczos with sharpening, which is not AI), videos 2x up to 1920x1080 in, written beside the input. engine cloud: a provider's upscaler (model?, provider?, scale?), which sends the file away. Arguments: path, scale?, engine?, "
                + placing + " Returns files, method (on_device or cloud) and detail." + privacy,
            input: VideoTools.schema(
                properties([
                    "path": ["type": "string"], "scale": ["type": "number"],
                    "engine": ["type": "string", "enum": ["device", "cloud"], "default": "device"],
                ]),
                required: ["path"]),
            output: VideoTools.anyObject, readOnly: false, idempotent: false)
    ) { args, context in
        await run(args, context, text: "Upscaled") { data, check, progress in
            try await VideoGenerate.upscale(data, check: check, progress: progress)
        }
    }

    static let interpolate = MCPTool(
        name: "folio_video_interpolate_frames",
        definition: MCPTools.definition(
            "folio_video_interpolate_frames", title: "Interpolate frames",
            description:
                "Smoother motion or slow motion by adding frames between the originals; factor 2-4 times the frames, same length, audio kept. engine device (default): Apple's frame-rate conversion (optical flow) on this Mac where macOS has it, else blending neighbouring frames (fast motion ghosts); nothing is sent. engine cloud: a provider's interpolation model. Arguments: path, factor?, engine?, "
                + placing + " Returns files, method and detail." + privacy,
            input: VideoTools.schema(
                properties([
                    "path": ["type": "string"], "factor": ["type": "integer", "default": 2],
                    "engine": ["type": "string", "enum": ["device", "cloud"], "default": "device"],
                ]),
                required: ["path"]),
            output: VideoTools.anyObject, readOnly: false, idempotent: false)
    ) { args, context in
        await run(args, context, text: "Interpolated") { data, check, progress in
            try await VideoGenerate.interpolate(data, check: check, progress: progress)
        }
    }

    // MARK: transition, edit

    static let transition = MCPTool(
        name: "folio_video_ai_transition",
        definition: MCPTools.definition(
            "folio_video_ai_transition", title: "AI transition between two clips",
            description:
                "Fills the space between two clips on one track with a generated clip: image-to-video from the left clip's last frame to the right clip's first frame (needs a model that takes a last frame). Over a gap if there is one, otherwise inserted between them, which moves what follows. Arguments: project, left_clip, right_clip (ids or {track, index}), prompt?, duration? (rounded up to what the model makes), model?, provider?, aspect_ratio?, output_folder?. The result carries action_id: folio_video_history undoes it. Two stills from the footage and the prompt are sent to the provider."
                + privacy,
            input: VideoTools.schema(
                [
                    "project": ["type": "string"], "left_clip": ["description": "clip id or {track, index}"],
                    "right_clip": ["description": "clip id or {track, index}"],
                    "prompt": ["type": "string"], "duration": ["type": "number"], "model": ["type": "string"],
                    "provider": ["type": "string", "enum": ["fal", "replicate"]],
                    "aspect_ratio": ["type": "string"], "output_folder": ["type": "string"],
                ], required: ["project", "left_clip", "right_clip"]),
            output: VideoTools.anyObject, readOnly: false, idempotent: false)
    ) { args, context in
        await run(args, context, text: "AI transition placed") { data, check, progress in
            try await VideoGenerate.transition(data, check: check, progress: progress)
        }
    }

    static let aiEdit = MCPTool(
        name: "folio_video_ai_edit",
        definition: MCPTools.definition(
            "folio_video_ai_edit", title: "AI edit of a clip",
            description:
                "Restyle or change a clip's trimmed range from a prompt (video_to_video). The range is cut to 720p and sent to the provider; the result replaces that range on the same track (mode replace, default; the original sound is detached and stays) or goes on a new track above (mode overlay, optional track). Clips up to 30 s, at normal speed. Arguments: project, clip, prompt, mode?, track?, model?, provider?, negative_prompt?, output_folder?. The result carries action_id: folio_video_history undoes it."
                + privacy,
            input: VideoTools.schema(
                [
                    "project": ["type": "string"], "clip": ["description": "clip id or {track, index}"], "prompt": ["type": "string"],
                    "negative_prompt": ["type": "string"],
                    "mode": ["type": "string", "enum": ["replace", "overlay"], "default": "replace"], "track": ["type": "string"],
                    "model": ["type": "string"],
                    "provider": ["type": "string", "enum": ["fal", "replicate"]], "output_folder": ["type": "string"],
                ], required: ["project", "clip", "prompt"]),
            output: VideoTools.anyObject, readOnly: false, idempotent: false)
    ) { args, context in
        await run(args, context, text: "AI edit placed") { data, check, progress in
            try await VideoGenerate.edit(data, check: check, progress: progress)
        }
    }
}
