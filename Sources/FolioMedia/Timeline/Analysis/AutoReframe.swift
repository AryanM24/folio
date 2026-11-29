import AVFoundation
import CoreGraphics
import FolioKit
import Vision

/// Finds where the subject is through a clip and turns it into a smoothed, keyframed crop,
/// all on this Mac with Vision: faces first, then people, then what the eye is drawn to
/// (attention saliency).
nonisolated enum AutoReframe {
    enum Subject: String, Sendable, CaseIterable {
        case auto, faces, people, salient, center
    }

    /// A subject position, as fractions of the upright frame (origin top-left, y down).
    struct Point: Equatable, Sendable {
        var time: Double
        var x: Double
        var y: Double
    }

    /// The subject centre in one frame, or `nil` when nothing was found.
    static func subject(in handler: VNImageRequestHandler, mode: Subject) throws -> (x: Double, y: Double)? {
        if mode == .center { return nil }
        if mode == .auto || mode == .faces {
            let faces = VNDetectFaceRectanglesRequest()
            try handler.perform([faces])
            if let box = union(of: faces.results?.map(\.boundingBox) ?? []) { return center(box) }
            if mode == .faces { return nil }
        }
        if mode == .auto || mode == .people {
            let people = VNDetectHumanRectanglesRequest()
            try handler.perform([people])
            if let box = union(of: people.results?.map(\.boundingBox) ?? []) { return center(box) }
            if mode == .people { return nil }
        }
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        try handler.perform([saliency])
        let objects = (saliency.results?.first as? VNSaliencyImageObservation)?.salientObjects ?? []
        guard let best = objects.max(by: { $0.confidence < $1.confidence }) else { return nil }
        return center(best.boundingBox)
    }

    /// Faces or bodies of similar size are framed together; a much smaller one (a bystander) is left out.
    static func union(of boxes: [CGRect]) -> CGRect? {
        guard let largest = boxes.map({ $0.width * $0.height }).max(), largest > 0 else { return nil }
        let near = boxes.filter { $0.width * $0.height >= largest * 0.25 }
        return near.dropFirst().reduce(near.first) { $0?.union($1) }
    }

    private static func center(_ box: CGRect) -> (x: Double, y: Double) { (Double(box.midX), 1 - Double(box.midY)) }

    /// The subject at each of `offsets` (timeline offsets into `clip`), found by reading the source once.
    static func track(
        _ url: URL, clip: Clip, offsets: [Time], mode: Subject, progress: AnalysisProgress? = nil
    ) async throws -> [Point] {
        let wanted = offsets.compactMap { o in clip.sourceTime(atOffset: o).map { (offset: o, source: $0) } }.sorted {
            $0.source < $1.source
        }
        guard let first = wanted.first, let last = wanted.last else { return [] }
        let orientation = try await VideoFrameReader.info(url, maxDimension: 480).2.orientation
        let range = CMTimeRange(start: first.source.cmTime, end: (last.source + Time(value: 1, timescale: 10)).cmTime)
        var found: [Point] = []
        var next = 0
        var previous: (x: Double, y: Double) = (0.5, 0.5)
        try await VideoFrameReader.read(url, maxDimension: 480, range: range, progress: progress) { time, pixels in
            try Task.checkCancellation()
            guard let t = Time(time) else { return }
            while next < wanted.count, wanted[next].source <= t {
                let at = wanted[next]
                next += 1
                let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: orientation)
                let hit = try subject(in: handler, mode: mode)
                if let hit { previous = hit }
                found.append(Point(time: at.offset.seconds, x: hit?.x ?? previous.x, y: hit?.y ?? previous.y))
            }
        }
        return found.sorted { $0.time < $1.time }
    }

    /// A steadier path: a median to drop one-frame misses, a virtual camera that holds still inside a
    /// dead zone and pans at a limited speed outside it, then a light blur both ways. `smoothing`
    /// 0 follows closely, 1 moves as little as it can.
    static func smooth(_ points: [Point], smoothing: Double) -> [Point] {
        guard points.count > 2 else { return points }
        let s = min(1, max(0, smoothing))
        func median(_ values: [Double]) -> [Double] {
            values.indices.map { i in
                let window = values[max(0, i - 2)...min(values.count - 1, i + 2)].sorted()
                return window[window.count / 2]
            }
        }
        func camera(_ target: [Double]) -> [Double] {
            let dead = 0.02 + 0.08 * s, speed = 0.9 - 0.6 * s
            var position = target[0]
            var out = [position]
            for i in 1..<target.count {
                let dt = max(0.001, points[i].time - points[i - 1].time)
                let d = target[i] - position
                if abs(d) > dead { position += (d > 0 ? 1 : -1) * min(abs(d) - dead * 0.5, speed * dt) }
                out.append(position)
            }
            return out
        }
        func blur(_ v: [Double]) -> [Double] {
            var out = v
            for _ in 0..<2 {
                let src = out
                for i in 1..<(src.count - 1) { out[i] = 0.25 * src[i - 1] + 0.5 * src[i] + 0.25 * src[i + 1] }
            }
            return out
        }
        let xs = blur(camera(median(points.map(\.x)))), ys = blur(camera(median(points.map(\.y))))
        return points.indices.map { Point(time: points[$0].time, x: xs[$0], y: ys[$0]) }
    }

    /// Drops keys the neighbours already describe, so a long clip doesn't get one per sample.
    static func thinned(_ points: [Point], tolerance: Double = 0.0015) -> [Point] {
        guard points.count > 2 else { return points }
        var out = [points[0]]
        for i in 1..<(points.count - 1) {
            let a = out[out.count - 1], b = points[i], c = points[i + 1]
            let t = (b.time - a.time) / max(0.0001, c.time - a.time)
            if abs(a.x + (c.x - a.x) * t - b.x) > tolerance || abs(a.y + (c.y - a.y) * t - b.y) > tolerance { out.append(b) }
        }
        out.append(points[points.count - 1])
        return out
    }

    /// Where the layer must sit so the subject is at the canvas centre (`Transform.position`: canvas
    /// fractions, y up), for a clip filled into the canvas at `zoom`. Clamped so no bar shows.
    static func position(
        subjectX x: Double, subjectY y: Double, sourceAspect: Double, canvasAspect: Double, zoom: Double
    ) -> (x: Double, y: Double) {
        let wide = sourceAspect > canvasAspect
        let width = (wide ? sourceAspect / canvasAspect : 1) * zoom
        let height = (wide ? 1 : canvasAspect / sourceAspect) * zoom
        func clamp(_ v: Double, _ limit: Double) -> Double { min(limit, max(-limit, v)) }
        return (clamp((0.5 - x) * width, (width - 1) / 2), clamp((y - 0.5) * height, (height - 1) / 2))
    }
}
