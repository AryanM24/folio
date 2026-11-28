import AVFoundation  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import Testing
import VideoToolbox

@testable import FolioConvert

/// The software encoders AVFoundation falls back to when the hardware one is busy refuse some keys;
/// creating an input with them throws an Objective-C exception, so `fitted` must drop them first.
@Suite struct VideoSettingsTests {
    @Test(arguments: [AVVideoCodecType.h264, .hevc, .proRes422])
    func softwareEncodersGetSettingsTheyAccept(codec: AVVideoCodecType) throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "settings-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let output: [String: Any] = [
            AVVideoCodecKey: codec, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
            AVVideoEncoderSpecificationKey: [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false],
            // What the encoders send: ProRes takes only the frame-rate hint.
            AVVideoCompressionPropertiesKey: codec == .proRes422
                ? [AVVideoExpectedSourceFrameRateKey: 30] as [String: Any]
                : [
                    AVVideoQualityKey: 0.6, AVVideoExpectedSourceFrameRateKey: 30,
                    kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String: true,
                    kVTCompressionPropertyKey_DataRateLimits as String: [250_000, 1.0],
                ],
        ]
        let fitted = try #require(VideoSettings.fitted(output, writer: writer, fallbackBitRate: 2_000_000))
        #expect(writer.canApply(outputSettings: fitted, forMediaType: .video))
        _ = AVAssetWriterInput(mediaType: .video, outputSettings: fitted)  // would throw (crash) if refused
    }
}
