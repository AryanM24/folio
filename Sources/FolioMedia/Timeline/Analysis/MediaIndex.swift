import AVFoundation
import FolioKit
import ImageIO
import UniformTypeIdentifiers
import Vision

/// What is on screen in a file, from a handful of sampled frames: Vision's scene and object
/// labels, any text in the picture (OCR), and a feature print for "find shots like this".
/// All on this Mac, cached by file fingerprint like every analysis.
nonisolated enum MediaIndex {
    struct Frame: Codable, Equatable, Sendable {
        /// Source seconds.
        var time: Double
        /// Vision label to confidence, the ones above `minimumLabelConfidence`.
        var labels: [String: Float]
        /// Text read off the picture.
        var text: [String]
        /// A `VNFeaturePrintObservation`, archived; `nil` when Vision couldn't make one.
        var print: Data?
    }

    struct Index: Codable, Equatable, Sendable {
        var duration: Double
        /// Seconds between samples (the frames are evenly spaced).
        var step: Double
        var frames: [Frame]
    }

    static let minimumLabelConfidence: Float = 0.25
    static let maxLabelsPerFrame = 12
    static let maxTextPerFrame = 12
    /// A new version when what's stored changes, so old entries stop matching.
    static let version = 1

    static func index(
        of url: URL, frames wanted: Int = 32, cache: AnalysisCache? = .shared, progress: AnalysisProgress? = nil
    ) async throws -> Index {
        let count = min(64, max(1, wanted))
        let compute = { try await build(url, count: count, progress: progress) }
        guard let cache else { return try await compute() }
        return try await cache.value(
            try AnalysisCache.Key("media-index", version: version, media: url, parameters: ["\(count)"]), compute: compute)
    }

    private static func build(_ url: URL, count: Int, progress: AnalysisProgress?) async throws -> Index {
        var images: [(Double, CGImage)] = []
        var duration = 0.0
        var step = 1.0
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 768,
                    ] as CFDictionary)
            else { throw FolioError("Couldn't read \(url.lastPathComponent) as an image.") }
            images = [(0, image)]
        } else {
            let asset = AVURLAsset(url: url)
            guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
                throw FolioError("\(url.lastPathComponent) has no picture.")
            }
            duration = try await asset.load(.duration).seconds
            let n = max(1, min(count, Int(duration.rounded(.up))))
            step = duration / Double(n)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 768, height: 768)
            generator.requestedTimeToleranceBefore = CMTime(seconds: step / 2, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: step / 2, preferredTimescale: 600)
            let times = (0..<n).map { CMTime(seconds: (Double($0) + 0.5) * step, preferredTimescale: 6000) }
            for await result in generator.images(for: times) {
                try Task.checkCancellation()
                if let image = try? result.image { images.append((result.requestedTime.seconds, image)) }
                progress?(Double(images.count) / Double(n) * 0.5)
            }
            images.sort { $0.0 < $1.0 }
        }
        var frames: [Frame] = []
        for (n, (time, image)) in images.enumerated() {
            try Task.checkCancellation()
            frames.append(analyse(image, at: time))
            progress?(0.5 + Double(n + 1) / Double(images.count) * 0.5)
        }
        return Index(duration: duration, step: step, frames: frames)
    }

    /// Labels, text and feature print for one picture.
    static func analyse(_ image: CGImage, at time: Double) -> Frame {
        let classify = VNClassifyImageRequest()
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .fast
        text.usesLanguageCorrection = false
        let print = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: image).perform([classify, text, print])
        var labels: [String: Float] = [:]
        for o in (classify.results ?? []).filter({ $0.confidence >= minimumLabelConfidence }).prefix(maxLabelsPerFrame) {
            labels[o.identifier.replacingOccurrences(of: "_", with: " ")] = o.confidence
        }
        let words = (text.results ?? []).compactMap { $0.topCandidates(1).first }
            .filter { $0.confidence >= 0.5 }.map { String($0.string.prefix(80)) }
        let data = print.results?.first.flatMap { try? NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true) }
        return Frame(time: time, labels: labels, text: Array(words.prefix(maxTextPerFrame)), print: data)
    }

    /// A picture's feature print, for "like this".
    static func featurePrint(of image: CGImage) -> Data? {
        let request = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return request.results?.first.flatMap { try? NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true) }
    }

    /// How far apart two feature prints are (0 is identical), or `nil` if either can't be read.
    static func distance(_ a: Data, _ b: Data) -> Float? {
        func read(_ d: Data) -> VNFeaturePrintObservation? {
            try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: d)
        }
        guard let x = read(a), let y = read(b) else { return nil }
        var out: Float = 0
        return (try? x.computeDistance(&out, to: y)) != nil ? out : nil
    }

    /// A picture of `url` at `time` (the file itself for an image), small enough for Vision.
    static func image(of url: URL, at time: Double) async throws -> CGImage {
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 768,
                    ] as CFDictionary)
            else { throw FolioError("Couldn't read \(url.lastPathComponent) as an image.") }
            return image
        }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 768, height: 768)
        let length = try await asset.load(.duration).seconds
        return try await generator.image(at: CMTime(seconds: min(max(0, time), max(0, length - 0.05)), preferredTimescale: 6000)).image
    }
}
