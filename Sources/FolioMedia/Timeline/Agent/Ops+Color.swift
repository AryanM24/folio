import AVFoundation
import FolioKit
import Foundation
import ImageIO

/// Frames for colour work: one clip alone as the edit shows it, or a file's frame.
nonisolated enum ClipFrame {
    /// The picture at timeline `time`. With `clip`, every other clip is hidden (and captions
    /// off), so its own look is read without what's layered over or under it. Effects whose
    /// keys are in `without` are left off that clip, e.g. the grade being recomputed.
    static func render(
        _ p: Project, clip: ClipID?, at time: Time, without: Set<String> = [], maxDimension: Int = 640, captions: Bool = false
    ) async throws -> CGImage {
        var q = p
        if let clip {
            for t in q.tracks.indices {
                for c in q.tracks[t].clips.indices {
                    let hit = q.tracks[t].clips[c].id == clip
                    q.tracks[t].clips[c].isEnabled = q.tracks[t].clips[c].isEnabled && hit
                    if hit { q.tracks[t].clips[c].effects.removeAll { without.contains(VideoOps.key(of: $0.kind)) } }
                }
            }
        }
        if !captions { q.captions = [] }
        var options = RenderOptions()
        options.analysis = CachedAnalysis()
        options.scale = min(1, Double(maxDimension) / Double(max(q.settings.canvas.width, q.settings.canvas.height, 1)))
        let render = try await TimelineBuilder.build(q, options: options)
        let at = min(max(0, time.seconds), max(0, render.duration.seconds - q.frameDuration.seconds))
        return try await TimelineExport.still(TimelineMovie(render, project: q), at: Time(seconds: at).cmTime)
    }

    /// A still image, or the frame of a movie at `seconds`.
    static func file(_ url: URL, at seconds: Double) async throws -> CGImage {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        {
            return image
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        return try await generator.image(at: Time(seconds: max(0, seconds)).cmTime).image
    }
}

/// `match_color`: grade a clip so a frame of it looks like a frame of a reference.
nonisolated extension VideoOps {
    static let colorOps: [String: OpHandler] = [
        "match_color": OpHandler(keys: ["clip", "clips", "track", "reference", "at", "strength", "method"]) { a, p, context in
            let ids = try clipIDs(a, in: p)
            guard let ref = try a.object("reference") else {
                throw a.fail("“reference” is {clip, at?} (a clip on the timeline) or {path, at?} (an image or movie file).")
            }
            try ref.only(["clip", "path", "at"])
            let method = try a.choice("method", ColorMatch.Method.self) ?? .stats
            let strength = try a.double("strength", in: 0...1) ?? 1
            let referenceFrame: CGImage
            if ref.has("clip") {
                let id = try clipRef(ref.values["clip"]!, in: p)
                guard let clip = p.clip(id) else { throw EditError.clipNotFound }
                let offset = try ref.time("at") ?? Time(seconds: clip.duration.seconds / 2)
                referenceFrame = try await ClipFrame.render(p, clip: id, at: clip.start + min(offset, clip.duration), maxDimension: 480)
            } else if ref.has("path") {
                referenceFrame = try await ClipFrame.file(
                    try context.check(try ref.requiredString("path"), false), at: try ref.double("at") ?? 0)
            } else {
                throw ref.fail("Give a reference “clip” or “path”.")
            }
            let reference = ColorScopes(referenceFrame)
            var matched: [[String: Any]] = []
            for id in ids {
                guard let clip = p.clip(id) else { throw EditError.clipNotFound }
                let offset = try a.time("at") ?? Time(seconds: clip.duration.seconds / 2)
                let frame = try await ClipFrame.render(
                    p, clip: id, at: clip.start + min(offset, clip.duration), without: ["grade"], maxDimension: 480)
                // Keep the clip's own grade settings; only the matched ones change.
                var base = Grade()
                if case .grade(let g)? = clip.effects.first(where: { VideoOps.key(of: $0.kind) == "grade" })?.kind { base = g }
                let grade = ColorMatch.correction(
                    target: ColorScopes(frame), reference: reference, method: method, strength: strength, into: base)
                try update(id, in: &p) { clip in
                    if let i = clip.effects.firstIndex(where: { VideoOps.key(of: $0.kind) == "grade" }) {
                        clip.effects[i].kind = .grade(grade)
                    } else {
                        clip.effects.append(Effect(.grade(grade)))
                    }
                }
                matched.append([
                    "clip": id.description, "gain": [grade.gain.red, grade.gain.green, grade.gain.blue].map(VideoAgent.round3),
                    "offset": [grade.offset.red, grade.offset.green, grade.offset.blue].map(VideoAgent.round3),
                ])
            }
            return ["method": method.rawValue, "matched": matched]
        }
    ]
}
