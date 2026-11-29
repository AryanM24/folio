import FolioKit
import Foundation

/// Speech clean-up: spectral noise reduction, optionally with Voice Isolation and a speech EQ.
nonisolated extension VideoOps {
    /// Rolls off rumble and adds a little presence: a gentle voice EQ, applied only where none is set.
    static let speechEQ = [
        EQBand(kind: .highPass, frequency: 80, gain: 0, q: 0.7), EQBand(kind: .peak, frequency: 3_000, gain: 1.5, q: 0.9),
    ]

    static let audioCleanupOps: [String: OpHandler] = [
        "denoise_audio": OpHandler(keys: ["clip", "clips", "track", "strength", "voice_isolation", "preset"]) { a, p, _ in
            let ids = try clipIDs(a, in: p)
            let preset = try a.string("preset") ?? "none"
            guard ["none", "speech"].contains(preset) else { throw a.fail("“preset” is speech.") }
            // 0.5 turns steady noise down by about 12 dB and never boosts anything; 0 switches it off.
            let strength = try a.double("strength", in: 0...1) ?? (a.has("voice_isolation") && !a.has("preset") ? nil : 0.5)
            let isolate = try a.bool("voice_isolation")
            var changed = 0
            for id in ids {
                try update(id, in: &p) { clip in
                    guard clip.content.usesSourceTime else { return }
                    if let strength { clip.audio.noiseReduction = strength > 0 ? strength : nil }
                    if let isolate { clip.audio.isolateVoice = isolate }
                    if preset == "speech", clip.audio.eq?.isEmpty ?? true { clip.audio.eq = speechEQ }
                    changed += 1
                }
            }
            return [
                "clips": changed, "strength": strength ?? NSNull(),
                "note":
                    "Rendered on this Mac the first time it plays or renders; folio_video_preview lists it under pending_analysis until then.",
            ]
        }
    ]
}
