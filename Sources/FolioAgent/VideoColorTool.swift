import FolioConvert
import FolioKit
import FolioMedia
import Foundation

extension VideoTools {
    // MARK: folio_video_inspect_color

    static let inspectColor = MCPTool(
        name: "folio_video_inspect_color",
        definition: MCPTools.definition(
            "folio_video_inspect_color", title: "Read a frame's colour scopes",
            description:
                "Colour scopes of one frame of a .folio-video project as numbers, the way a colourist reads them: per channel (red, green, blue, luma) mean, min, max, 1st/50th/99th percentiles, percent clipped to black and white and a 16-bin histogram; the waveform as eight bands of luma (p5, median, p95 left to right); and the vectorscope (mean chroma, cast strength and angle, percent saturated, percent near the skin-tone line, and twelve 30-degree hue sectors). Levels are 0-1 on the display-encoded picture. time_s is timeline time; clip (an id from folio_video_project describe) shows that clip alone, with its grade and effects. image true also returns a picture of the scopes (histogram, waveform, vectorscope). Use it before and after a grade, or to decide how to match one shot to another (the match_color op does the matching). Read-only.",
            input: schema(
                [
                    "project": ["type": "string"], "time_s": ["type": "number", "default": 0],
                    "clip": ["type": "string", "description": "Clip id: scopes of this clip alone"],
                    "image": ["type": "boolean", "default": false],
                ], required: ["project"]),
            output: anyObject, readOnly: true, idempotent: true)
    ) { args, context in
        await output {
            let url = try existing(try args.requiredString("project"), context)
            let (json, png) = try await VideoAgent.inspectColor(
                url, time: try args.double("time_s") ?? 0, clip: try args.string("clip"), image: try args.bool("image") ?? false)
            return (json, "Scopes of \(url.lastPathComponent)", png)
        }
    }
}
