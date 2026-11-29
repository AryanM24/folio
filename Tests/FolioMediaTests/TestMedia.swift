import AVFoundation
import CoreVideo
import VideoToolbox

/// Short media files generated on the fly, so tests need no fixtures in the repo.
nonisolated enum TestMedia {
    /// The software H.264 encoder: the hardware one is shared with every other test and process, and
    /// clips made by the two differ in format, so lossless-join tests would see mismatched clips.
    static var softwareEncoder: [String: Any] { [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false] }

    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "FolioMediaTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// An H.264 .mov, `width`×`height`, one keyframe per frame so trims are exact. Frames ramp
    /// from black to white, or are all `level` (grey) when it's given.
    static func video(
        in folder: URL, seconds: Double = 2, fps: Int32 = 30, width: Int = 128, height: Int = 64, level: UInt8? = nil,
        name: String = "video.mov"
    ) async throws -> URL {
        let url = folder.appending(path: name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoEncoderSpecificationKey: TestMedia.softwareEncoder,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: 1],
            ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let frames = Int(seconds * Double(fps))
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            guard let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, Int32(level ?? UInt8(i * 255 / frames)), CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps)) else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return url
    }

    /// A mono 44.1 kHz WAV: a sine at `amplitude` for `seconds`.
    static func tone(in folder: URL, seconds: Double = 1, amplitude: Float = 0.5) throws -> URL {
        let url = folder.appending(path: "tone.wav")
        let rate = 44_100.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * rate)),
            let samples = buffer.floatChannelData?[0]
        else { throw CocoaError(.fileWriteUnknown) }
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) {
            samples[i] = amplitude * sin(2 * .pi * 440 * Float(i) / Float(rate))
        }
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            ])
        try file.write(from: buffer)
        return url
    }
}
