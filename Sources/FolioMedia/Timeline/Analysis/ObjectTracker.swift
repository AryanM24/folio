import AVFoundation
import FolioKit
import Vision

/// Follows one object through a stretch of a movie from a box drawn on one frame
/// (`VNTrackObjectRequest`), for tracked masks. Every frame is fed to the tracker, but only
/// a sample every `interval` is kept; the mask interpolates between them.
nonisolated enum ObjectTracker {
    struct Sample: Equatable, Sendable {
        /// Source time.
        var time: Time
        /// Fractions of the upright frame, origin top-left, y down.
        var rect: Rect
    }

    struct Result: Equatable, Sendable {
        var samples: [Sample]
        /// Source time where the object was lost (the tracker's confidence fell), if it was.
        var lostAt: Time?
    }

    /// Samples at most this many keyframes, however long the stretch.
    static let maxSamples = 1200

    static func track(
        _ url: URL, from box: Rect, at start: Time, until end: Time, interval: Time = Time(value: 1, timescale: 10),
        maxDimension: Int = 640
    ) async throws -> Result {
        guard end > start else { return Result(samples: [Sample(time: start, rect: box)], lostAt: nil) }
        let span = (end - start).seconds
        let step = Time(seconds: max(interval.seconds, span / Double(maxSamples)))
        let range = CMTimeRange(start: start.cmTime, end: end.cmTime)
        let orientation = try await VideoFrameReader.info(url, maxDimension: maxDimension).2.orientation
        let handler = VNSequenceRequestHandler()
        var samples = [Sample(time: start, rect: box)]
        var observation = VNDetectedObjectObservation(boundingBox: visionBox(box))
        var next = start + step
        var lost: Time?
        try await VideoFrameReader.read(url, maxDimension: maxDimension, range: range) { time, pixels in
            try Task.checkCancellation()
            guard lost == nil, let t = Time(time), t > start else { return }
            let request = VNTrackObjectRequest(detectedObjectObservation: observation)
            request.trackingLevel = .accurate
            try handler.perform([request], on: pixels, orientation: orientation)
            guard let found = request.results?.first as? VNDetectedObjectObservation, found.confidence > 0.25 else {
                lost = t
                return
            }
            observation = found
            if t >= next {
                samples.append(Sample(time: t, rect: rect(of: found.boundingBox)))
                next = t + step
            }
        }
        return Result(samples: samples, lostAt: lost)
    }

    /// Vision's boxes are y up.
    static func visionBox(_ r: Rect) -> CGRect {
        CGRect(x: r.x, y: 1 - r.y - r.height, width: r.width, height: r.height)
    }

    static func rect(of box: CGRect) -> Rect {
        Rect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }

    /// The samples as mask keyframes in `clip`'s offsets (samples outside the clip's media are dropped).
    static func keyframes(_ samples: [Sample], in clip: Clip) -> Keyframed<Rect>? {
        let tick = Time(value: 1, timescale: 1000)
        let keys = samples.compactMap { s in
            clip.timelineRange(forSource: TimeRange(start: s.time, duration: tick)).map { ($0.start - clip.start, s.rect) }
        }
        guard let first = keys.first else { return nil }
        var rect = Keyframed(first.1)
        for (offset, value) in keys { rect.set(value, at: offset) }
        return rect
    }
}
