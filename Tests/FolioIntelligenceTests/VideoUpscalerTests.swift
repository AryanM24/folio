@preconcurrency import AVFoundation
import CoreVideo
import Testing

@testable import FolioIntelligence

@Suite("Video upscaling", .timeLimit(.minutes(3)))
struct VideoUpscalerTests {
    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "folio-upscale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// One second of H.264 at 10 fps with a moving bar, so frames differ.
    static func video(in folder: URL, width: Int = 160, height: Int = 96) async throws -> URL {
        let url = folder.appending(path: "clip.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for i in 0..<10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            let frame = try #require(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            let base = CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(frame)
            for y in 0..<height {
                for x in 0..<width {
                    let on = (x / 8 + i) % 4 == 0
                    for c in 0..<3 { base[y * stride + x * 4 + c] = on ? 230 : 30 }
                    base[y * stride + x * 4 + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(frame, [])
            adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    /// `video` with a one-second tone, so the result has to carry audio across.
    static func withAudio(_ video: URL, in folder: URL) async throws -> URL {
        let wav = folder.appending(path: "tone.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
        buffer.frameLength = 44_100
        for i in 0..<44_100 { buffer.floatChannelData![0][i] = 0.3 * sin(Float(i) * 2 * .pi * 440 / 44_100) }
        try AVAudioFile(forWriting: wav, settings: format.settings).write(from: buffer)
        let composition = AVMutableComposition()
        let picture = AVURLAsset(url: video), sound = AVURLAsset(url: wav)
        let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
        try composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(range, of: try await picture.loadTracks(withMediaType: .video)[0], at: .zero)
        try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(range, of: try await sound.loadTracks(withMediaType: .audio)[0], at: .zero)
        let out = folder.appending(path: "clip with sound.mov")
        try await AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)!.export(to: out, as: .mov)
        return out
    }

    @Test func doublesTheSizeAndKeepsEveryFrameAndTheSound() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await Self.withAudio(try await Self.video(in: folder), in: folder)
        let output = try await VideoUpscaler.upscale(source)
        #expect(output.lastPathComponent == "clip with sound 2x.mov")
        let asset = AVURLAsset(url: output)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 320, height: 192))
        #expect(abs(try await asset.load(.duration).seconds - 1) < 0.15)
        #expect(try await !asset.loadTracks(withMediaType: .audio).isEmpty)
        let reader = try AVAssetReader(asset: asset)
        let frames = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(frames)
        reader.startReading()
        var count = 0
        while let sample = frames.copyNextSampleBuffer() { if CMSampleBufferGetNumSamples(sample) > 0 { count += 1 } }
        #expect(count == 10)
    }

    @Test func refusesVideosPast1080p() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let big = try await Self.video(in: folder, width: 2048, height: 1088)
        await #expect(throws: IntelligenceError.self) { try await VideoUpscaler.upscale(big) }
    }

    @Test func saysWhetherItIsAI() {
        #expect(VideoUpscaler.methodDescription.contains(VideoUpscaler.usesMachineLearning ? "model" : "not AI"))
    }
}
