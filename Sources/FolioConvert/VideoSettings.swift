import AVFoundation
import VideoToolbox

nonisolated enum VideoSettings {
    /// `output`, or the nearest settings the encoder accepts. When the hardware encoder is busy,
    /// AVFoundation falls back to software encoders that refuse some optional keys (speed priority,
    /// data-rate caps, a quality target for H.264, ProRes's frame-rate hint), and creating the input with them throws an
    /// Objective-C exception that would crash the app. Drops those keys in order, swapping a quality
    /// target for `fallbackBitRate`; `nil` when even the plain settings don't apply.
    static func fitted(_ output: [String: Any], writer: AVAssetWriter, fallbackBitRate: Int) -> [String: Any]? {
        if writer.canApply(outputSettings: output, forMediaType: .video) { return output }
        guard var properties = output[AVVideoCompressionPropertiesKey] as? [String: Any] else { return nil }
        var settings = output
        let steps: [(inout [String: Any]) -> Void] = [
            { $0[kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String] = nil },
            { $0[kVTCompressionPropertyKey_DataRateLimits as String] = nil },
            { p in
                guard p[AVVideoQualityKey] != nil else { return }
                p[AVVideoQualityKey] = nil
                p[AVVideoAverageBitRateKey] = p[AVVideoAverageBitRateKey] ?? fallbackBitRate
            },
            // Only a hint, and the software ProRes encoder refuses it.
            { $0[AVVideoExpectedSourceFrameRateKey] = nil },
        ]
        for step in steps {
            step(&properties)
            settings[AVVideoCompressionPropertiesKey] = properties
            if writer.canApply(outputSettings: settings, forMediaType: .video) { return settings }
        }
        return nil
    }
}
