@preconcurrency import AVFoundation
import CoreImage
import FolioKit
import Foundation
import VideoToolbox

/// Makes motion smoother by adding frames between the originals, on this Mac: VideoToolbox's
/// frame-rate conversion (optical flow) where macOS has it, and a cross-blend of neighbouring
/// frames where it doesn't. Blending is honest but not magic: fast motion ghosts.
nonisolated enum FrameInterpolation {
    static let maxFactor = 4

    static var usesMachineLearning: Bool {
        guard #available(macOS 15.4, *) else { return false }
        if #available(macOS 26, *) { return VTFrameRateConversionConfiguration.isSupported }
        return VTFrameRateConversionConfiguration.processorSupported
    }

    static var methodDescription: String {
        usesMachineLearning
            ? "Adds frames with Apple's on-device optical-flow frame-rate conversion"
            : "Adds frames by blending neighbouring frames (this Mac has no frame-rate conversion; fast motion will ghost)"
    }

    /// A new "name 2x fps.mov" in `folder`: `factor` times the frames, same length, audio kept.
    static func interpolate(_ url: URL, factor: Int, into folder: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        guard (2...maxFactor).contains(factor) else { throw FolioError("“factor” must be 2, 3 or 4.") }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw FolioError("\(url.lastPathComponent) has no video.")
        }
        let (natural, transform, duration) = try await (track.load(.naturalSize), track.load(.preferredTransform), asset.load(.duration))
        let (width, height) = (Int(natural.width.rounded()) / 2 * 2, Int(natural.height.rounded()) / 2 * 2)
        guard width > 0, height > 0, width <= 4096, height <= 4096 else {
            throw FolioError(
                "Frame interpolation handles videos up to 4096 pixels on a side; this one is \(Int(natural.width))×\(Int(natural.height)).")
        }
        let silent = FileManager.default.temporaryDirectory.appending(path: "folio-interp-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: silent) }
        try await write(
            asset, track, to: silent, width: width, height: height, transform: transform, factor: factor, duration: duration.seconds,
            progress: progress)

        let name = url.deletingPathExtension().lastPathComponent + " \(factor)x fps"
        let destination = Downloader.freeURL(name: name, ext: "mov", in: folder)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        if audio.isEmpty {
            try FileManager.default.moveItem(at: silent, to: destination)
        } else {
            try await mux(video: silent, audio: audio, duration: duration, to: destination)
        }
        return destination
    }

    private static func write(
        _ asset: AVAsset, _ track: AVAssetTrack, to output: URL, width: Int, height: Int, transform: CGAffineTransform, factor: Int,
        duration: Double, progress: (@Sendable (Double) -> Void)?
    ) async throws {
        let reader = try AVAssetReader(asset: asset)
        let source = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        source.alwaysCopiesSampleData = true
        reader.add(source)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height])
        input.transform = transform
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else {
            throw FolioError((reader.error ?? writer.error)?.localizedDescription ?? "Folio couldn't read this video.")
        }
        writer.startSession(atSourceTime: .zero)
        let context = CIContext()
        let synth = Synthesizer(width: width, height: height, context: context)
        let phases = (1..<factor).map { Float($0) / Float(factor) }

        func append(_ image: CIImage, at time: CMTime) async throws {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(3)) }
            guard let pool = adaptor.pixelBufferPool else { throw FolioError("Folio couldn't start the encoder.") }
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
                throw FolioError("Ran out of memory.")
            }
            context.render(image, to: buffer)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw FolioError(writer.error?.localizedDescription ?? "Folio couldn't write a frame.")
            }
        }

        do {
            var previous: (buffer: CVPixelBuffer, time: CMTime)?
            func next() -> (buffer: CVPixelBuffer, time: CMTime)? {
                while let sample = source.copyNextSampleBuffer() {
                    if let b = CMSampleBufferGetImageBuffer(sample) { return (b, CMSampleBufferGetPresentationTimeStamp(sample)) }
                }
                return nil
            }
            while let current = next() {
                try Task.checkCancellation()
                if let previous {
                    try await append(CIImage(cvPixelBuffer: previous.buffer), at: previous.time)
                    let made = try await synth.between(previous.buffer, current.buffer, phases: phases)
                    for (phase, image) in zip(phases, made) {
                        let t = previous.time + CMTimeMultiplyByFloat64(current.time - previous.time, multiplier: Float64(phase))
                        try await append(image, at: t)
                    }
                    if duration > 0 { progress?(min(current.time.seconds / duration, 1)) }
                }
                previous = current
            }
            if let previous { try await append(CIImage(cvPixelBuffer: previous.buffer), at: previous.time) }
            await synth.finish()
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw FolioError(writer.error?.localizedDescription ?? "Folio couldn't write the video.")
            }
        } catch {
            await synth.finish()
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
    }

    private static func mux(video: URL, audio: [AVAssetTrack], duration: CMTime, to destination: URL) async throws {
        let composition = AVMutableComposition()
        let made = AVURLAsset(url: video)
        if let source = try await made.loadTracks(withMediaType: .video).first,
            let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        {
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: try await made.load(.duration)), of: source, at: .zero)
            track.preferredTransform = try await source.load(.preferredTransform)
        }
        for source in audio {
            guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                continue
            }
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: .zero)
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw FolioError("Folio couldn't add the audio back.")
        }
        try await export.export(to: destination, as: .mov)
    }

    /// Makes the frames between two: with VideoToolbox when it's there, by blending when not.
    private actor Synthesizer {
        let width: Int, height: Int
        let context: CIContext
        private var vt: AnyObject?
        private var vtFailed = false

        init(width: Int, height: Int, context: CIContext) {
            self.width = width
            self.height = height
            self.context = context
        }

        func between(_ a: CVPixelBuffer, _ b: CVPixelBuffer, phases: [Float]) async throws -> [CIImage] {
            if #available(macOS 15.4, *), FrameInterpolation.usesMachineLearning, !vtFailed {
                do {
                    let session: ConversionSession
                    if let existing = vt as? ConversionSession {
                        session = existing
                    } else {
                        session = try ConversionSession(width: width, height: height, context: context)
                        vt = session
                    }
                    return try await session.between(a, b, phases: phases)
                } catch {
                    vtFailed = true  // fall back for the rest of the clip
                }
            }
            let (x, y) = (CIImage(cvPixelBuffer: a), CIImage(cvPixelBuffer: b))
            return phases.map { phase in
                x.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": y, "inputTime": Double(phase)])
                    .cropped(to: x.extent)
            }
        }

        func finish() async {
            if #available(macOS 15.4, *), let session = vt as? ConversionSession { session.end() }
            vt = nil
        }
    }
}

@available(macOS 15.4, *)
nonisolated private final class ConversionSession: @unchecked Sendable {
    let processor = VTFrameProcessor()
    let configuration: VTFrameRateConversionConfiguration
    let context: CIContext
    let width: Int, height: Int

    init(width: Int, height: Int, context: CIContext) throws {
        guard
            let configuration = VTFrameRateConversionConfiguration(
                frameWidth: width, frameHeight: height, usePrecomputedFlow: false, qualityPrioritization: .normal,
                revision: VTFrameRateConversionConfiguration.defaultRevision)
        else { throw FolioError("Frame-rate conversion doesn't take frames of this size.") }
        self.configuration = configuration
        self.context = context
        self.width = width
        self.height = height
        try processor.startSession(configuration: configuration)
    }

    func end() { processor.endSession() }

    private func buffer(_ attributes: [String: Any]) throws -> CVPixelBuffer {
        var attributes = attributes
        attributes[kCVPixelBufferWidthKey as String] = width
        attributes[kCVPixelBufferHeightKey as String] = height
        let format = (attributes[kCVPixelBufferPixelFormatTypeKey as String] as? NSNumber)?.uint32Value ?? kCVPixelFormatType_32BGRA
        var out: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, format, attributes as CFDictionary, &out) == kCVReturnSuccess, let out else {
            throw FolioError("Ran out of memory.")
        }
        CVBufferSetAttachment(out, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(out, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(out, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        return out
    }

    private func frame(_ source: CVPixelBuffer, time: CMTime) throws -> VTFrameProcessorFrame {
        let converted = try buffer(configuration.sourcePixelBufferAttributes)
        context.render(CIImage(cvPixelBuffer: source), to: converted)
        guard let frame = VTFrameProcessorFrame(buffer: converted, presentationTimeStamp: time) else {
            throw FolioError("Frame-rate conversion couldn't take a frame.")
        }
        return frame
    }

    func between(_ a: CVPixelBuffer, _ b: CVPixelBuffer, phases: [Float]) async throws -> [CIImage] {
        let outputs = try phases.map { _ in try buffer(configuration.destinationPixelBufferAttributes) }
        let frames = try outputs.enumerated().map { i, b in
            guard let f = VTFrameProcessorFrame(buffer: b, presentationTimeStamp: CMTime(value: CMTimeValue(i + 1), timescale: 1000)) else {
                throw FolioError("Frame-rate conversion couldn't make a frame.")
            }
            return f
        }
        guard
            let parameters = VTFrameRateConversionParameters(
                sourceFrame: try frame(a, time: .zero), nextFrame: try frame(b, time: CMTime(value: 1000, timescale: 1000)),
                opticalFlow: nil,
                interpolationPhase: phases, submissionMode: .random, destinationFrames: frames)
        else { throw FolioError("Frame-rate conversion refused these frames.") }
        try await processor.process(parameters: parameters)
        return outputs.map { CIImage(cvPixelBuffer: $0) }
    }
}
