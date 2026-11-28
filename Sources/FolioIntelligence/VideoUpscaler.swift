@preconcurrency import AVFoundation
import CoreImage
import CoreVideo
import FolioImage
public import Foundation

/// Doubles a video's resolution, frame by frame, through FolioImage's `SuperResolution`.
///
/// Checked against the macOS 26.2 SDK headers (`VTFrameProcessor_LowLatencySuperResolutionScaler.h`):
/// `VTLowLatencySuperResolutionScalerConfiguration` is macOS 26+, needs no model download, takes
/// 1.5× or 2× on frames up to 1280² (so frames are tiled, as for images). The other scaler,
/// `VTSuperResolutionScalerConfiguration`, only does 4× and needs a model download, so Folio skips it.
/// Before macOS 26, or where the scaler isn't supported, frames go through Lanczos plus a light
/// sharpen instead, and the app says plainly that this isn't AI.
public nonisolated enum VideoUpscaler {
    /// Output at most 3840×2160 (4K), so the input is at most 1920×1080.
    static let maxInputPixels = 1920 * 1080

    public static var usesMachineLearning: Bool { SuperResolution.isAvailable }

    /// How the app and the catalog describe what will happen, honestly.
    public static var methodDescription: String {
        usesMachineLearning
            ? "Doubles the resolution with Apple's on-device super-resolution model"
            : "Doubles the resolution with Lanczos resampling and sharpening (not AI)"
    }

    /// A new "Name 2x.mov" (HEVC, audio copied as it is) next to `url`.
    public static func upscale(_ url: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw IntelligenceError(.unsupportedInput, "\(url.lastPathComponent) has no video.")
        }
        let (size, transform, duration) = try await (track.load(.naturalSize), track.load(.preferredTransform), asset.load(.duration))
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard width > 0, height > 0 else {
            throw IntelligenceError(.unsupportedInput, "\(url.lastPathComponent) has no frames Folio can read.")
        }
        guard width * height <= maxInputPixels else {
            throw IntelligenceError(.unsupportedInput, "Folio upscales videos up to 1920×1080; this one is \(width)×\(height).")
        }
        let folder = url.deletingLastPathComponent()
        let silent = FileManager.default.temporaryDirectory.appending(path: "folio-upscale-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: silent) }
        try await writeVideo(
            asset: asset, track: track, to: silent, width: width * 2, height: height * 2, transform: transform,
            duration: duration.seconds, progress: progress)

        let destination = unique(in: folder, name: url.deletingPathExtension().lastPathComponent + " 2x", ext: "mov")
        let audio = try await asset.loadTracks(withMediaType: .audio)
        if audio.isEmpty {
            try FileManager.default.moveItem(at: silent, to: destination)
        } else {
            try await mux(video: silent, audioFrom: asset, audio: audio, duration: duration, to: destination)
        }
        return destination
    }

    /// Reads frames as BGRA, upscales each and writes HEVC. Blocking reads, renders and appends run
    /// on a dispatch queue (`offPool`); only the scaler's own async work stays in Swift concurrency.
    private static func writeVideo(
        asset: AVAsset, track: AVAssetTrack, to output: URL, width: Int, height: Int, transform: CGAffineTransform,
        duration: Double, progress: (@Sendable (Double) -> Void)?
    ) async throws {
        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(
            track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        readerOutput.alwaysCopiesSampleData = false
        reader.add(readerOutput)

        let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height])
        input.transform = transform
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height, kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ])
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else {
            throw IntelligenceError(
                .unsupportedInput, (reader.error ?? writer.error)?.localizedDescription ?? "Folio couldn't read this video.")
        }
        writer.startSession(atSourceTime: .zero)
        let context = CIContext(options: [.name: "Folio Upscale"])
        let box = Box(reader: reader, readerOutput: readerOutput, writer: writer, input: input, adaptor: adaptor)
        do {
            while true {
                try Task.checkCancellation()
                guard let frame = try await offPool({ box.next() }) else { break }
                let image = try await SuperResolution.upscaled(CIImage(cvPixelBuffer: frame.buffer), factor: 2)
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
                try await offPool { try box.append(image, at: frame.time, context: context) }
                if duration > 0 { progress?(min(frame.time.seconds / duration, 1)) }
            }
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw IntelligenceError(.unsupportedInput, writer.error?.localizedDescription ?? "Folio couldn't write the upscaled video.")
            }
        } catch {
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
    }

    /// The upscaled picture with the original's audio, copied without re-encoding.
    private static func mux(video: URL, audioFrom asset: AVAsset, audio: [AVAssetTrack], duration: CMTime, to destination: URL) async throws
    {
        let composition = AVMutableComposition()
        let upscaled = AVURLAsset(url: video)
        let range = CMTimeRange(start: .zero, duration: duration)
        if let source = try await upscaled.loadTracks(withMediaType: .video).first,
            let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        {
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: try await upscaled.load(.duration)), of: source, at: .zero)
            track.preferredTransform = try await source.load(.preferredTransform)
        }
        for source in audio {
            guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                continue
            }
            try track.insertTimeRange(range, of: source, at: .zero)
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw IntelligenceError(.unsupportedInput, "Folio couldn't add the audio back.")
        }
        try await export.export(to: destination, as: .mov)
    }

    private static func unique(in folder: URL, name: String, ext: String) -> URL {
        var candidate = folder.appending(path: "\(name).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
            candidate = folder.appending(path: "\(name) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    /// The reader and writer, used from one queue job at a time (the loop awaits each).
    private final class Box: @unchecked Sendable {
        let reader: AVAssetReader
        let readerOutput: AVAssetReaderTrackOutput
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor

        init(
            reader: AVAssetReader, readerOutput: AVAssetReaderTrackOutput, writer: AVAssetWriter, input: AVAssetWriterInput,
            adaptor: AVAssetWriterInputPixelBufferAdaptor
        ) {
            self.reader = reader
            self.readerOutput = readerOutput
            self.writer = writer
            self.input = input
            self.adaptor = adaptor
        }

        struct Frame: @unchecked Sendable {
            let buffer: CVPixelBuffer
            let time: CMTime
        }

        func next() -> Frame? {
            while let sample = readerOutput.copyNextSampleBuffer() {
                if let buffer = CMSampleBufferGetImageBuffer(sample) {
                    return Frame(buffer: buffer, time: CMSampleBufferGetPresentationTimeStamp(sample))
                }
            }
            return nil
        }

        func append(_ image: CIImage, at time: CMTime, context: CIContext) throws {
            guard let pool = adaptor.pixelBufferPool else {
                throw IntelligenceError(.unsupportedInput, "Folio couldn't start the encoder.")
            }
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
                throw IntelligenceError(.unsupportedInput, "Upscaling ran out of memory.")
            }
            context.render(image, to: buffer)
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw IntelligenceError(.unsupportedInput, writer.error?.localizedDescription ?? "Folio couldn't write a frame.")
            }
        }
    }
}
