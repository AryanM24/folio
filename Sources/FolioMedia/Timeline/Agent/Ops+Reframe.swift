import FolioKit
import Foundation

/// `reframe`: crops a clip to the canvas around its subject, on this Mac. Sets the canvas shape
/// when `aspect` is given, fills the canvas with the clip, and keyframes its position to follow
/// the subject (faces, then people, then what draws the eye) with a steady virtual camera.
nonisolated extension VideoOps {
    static let reframeOps: [String: OpHandler] = [
        "reframe": OpHandler(keys: ["clip", "clips", "track", "aspect", "quality", "subject", "zoom", "smoothing", "interval"]) {
            a, p, context in
            if a.has("aspect") || a.has("quality") {
                let canvas = AgentArgs(a.values.filter { ["aspect", "quality"].contains($0.key) }, context: a.context)
                try applySettings(canvas, to: &p)
            }
            let subject = try a.choice("subject", AutoReframe.Subject.self) ?? .auto
            let zoom = try a.double("zoom", in: 1...4) ?? 1
            let smoothing = try a.double("smoothing", in: 0...1) ?? 0.5
            let interval = try a.double("interval", in: 0.05...2) ?? 0.2
            let canvasAspect = Double(p.settings.canvas.width) / Double(p.settings.canvas.height)
            var results: [[String: Any]] = []
            for id in try clipIDs(a, in: p) {
                try update(id, in: &p) { _ in }  // refuses a locked track
                guard var clip = p.clip(id) else { throw EditError.clipNotFound }
                guard clip.content.usesSourceTime, let sourceID = clip.sourceID, let source = p.source(sourceID),
                    let w = source.width, let h = source.height, w > 0, h > 0
                else { throw a.fail("Only a picture or video clip can be reframed.") }
                let sourceAspect = Double(w) / Double(h)
                var positions: [(Time, Vec2)] = []
                if source.kind == .video, subject != .center {
                    let url = try context.check(try readable(source).path(percentEncoded: false), false)
                    let step = max(interval, clip.duration.seconds / 600)
                    let offsets = stride(from: 0.0, to: clip.duration.seconds, by: step).map { Time(seconds: $0) } + [clip.duration]
                    let points = AutoReframe.thinned(
                        AutoReframe.smooth(
                            try await AutoReframe.track(url, clip: clip, offsets: offsets, mode: subject), smoothing: smoothing))
                    positions = points.map {
                        let at = AutoReframe.position(
                            subjectX: $0.x, subjectY: $0.y, sourceAspect: sourceAspect, canvasAspect: canvasAspect, zoom: zoom)
                        return (p.snap(Time(seconds: $0.time)), Vec2(x: at.x, y: at.y))
                    }
                } else if source.kind == .image, subject != .center {
                    let frame = try await ClipFrame.file(try context.check(try readable(source).path(percentEncoded: false), false), at: 0)
                    let hit = try AutoReframe.subject(in: .init(cgImage: frame), mode: subject) ?? (0.5, 0.5)
                    let at = AutoReframe.position(
                        subjectX: hit.0, subjectY: hit.1, sourceAspect: sourceAspect, canvasAspect: canvasAspect, zoom: zoom)
                    positions = [(.zero, Vec2(x: at.x, y: at.y))]
                }
                clip.transform.fit = .fill
                clip.transform.scale.setConstant(zoom)
                clip.transform.rotation.setConstant(0)
                clip.transform.crop.setConstant(.zero)
                clip.transform.position.setConstant(.zero)
                if positions.count == 1 { clip.transform.position.setConstant(positions[0].1) }
                if positions.count > 1 { for (t, v) in positions { clip.transform.position.set(v, at: t) } }
                try update(id, in: &p) { $0 = clip }
                results.append(["clip": id.description, "keyframes": positions.count > 1 ? positions.count : 0])
            }
            return ["canvas": [p.settings.canvas.width, p.settings.canvas.height], "clips": results]
        }
    ]
}
