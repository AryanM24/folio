import AVFoundation
import AudioToolbox

/// Standard MIDI files, played through Apple's DLS synth (the system General MIDI bank) in an
/// offline AVAudioEngine, then encoded by AudioConverter like any other WAV.
nonisolated enum MIDIRender {
    static let soundBank = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
    static let rate = 44_100.0
    /// Notes ring on after the last event; this much tail keeps the release.
    static let tail = 2.0

    static func convert(_ job: Job) async throws -> Outcome {
        let wav = job.output.deletingLastPathComponent().appending(path: ".folio-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        let input = job.input
        // shortcut: the render can't see task cancellation; it runs far faster than real time, so a cancel lands when it ends.
        try await offPool { try render(input, to: wav) { job.progress($0 * 0.5) } }
        try Task.checkCancellation()
        var outcome = try await AudioConverter.convert(
            Job(
                input: wav, source: .wav, target: job.target, quality: job.quality, maxBytes: job.maxBytes, maxDimension: nil,
                stripMetadata: job.stripMetadata, verify: job.verify, output: job.output, progress: { job.progress(0.5 + $0 * 0.5) }))
        outcome.method = "render"
        outcome.fidelity = outcome.fidelity == .lossy ? .lossy : .visuallyLossless
        outcome.details["instruments"] = "General MIDI (system DLS bank)"
        outcome.warnings = outcome.warnings.filter { !$0.hasPrefix("lossless from here") }
        return outcome
    }

    static func inspect(_ url: URL) async throws -> [String: JSONValue] {
        try await offPool {
            let sequencer = AVAudioSequencer()
            try load(sequencer, url)
            let length = sequencer.tracks.map(\.lengthInSeconds).max() ?? 0
            return ["duration_s": .double((length * 1000).rounded() / 1000), "tracks": .int(Int64(sequencer.tracks.count))]
        }
    }

    /// Renders `midi` to 16-bit stereo WAV at 44.1 kHz.
    static func render(_ midi: URL, to wav: URL, progress: (Double) -> Void) throws {
        guard FileManager.default.fileExists(atPath: soundBank.path(percentEncoded: false)) else {
            throw ConvertError(
                .unsupportedInput, "This Mac has no General MIDI sound bank, so MIDI can't be played.",
                hint: "It lives at \(soundBank.path) on a standard macOS install.")
        }
        let engine = AVAudioEngine()
        let synth = AVAudioUnitMIDIInstrument(
            audioComponentDescription: AudioComponentDescription(
                componentType: kAudioUnitType_MusicDevice, componentSubType: kAudioUnitSubType_DLSSynth,
                componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        engine.attach(synth)
        engine.connect(synth, to: engine.mainMixerNode, format: nil)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)
        else { throw ConvertError(.internal, "Couldn't set up the MIDI renderer.") }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        defer { engine.stop() }
        let sequencer = AVAudioSequencer(audioEngine: engine)
        try load(sequencer, midi)
        for track in sequencer.tracks { track.destinationAudioUnit = synth }
        let length = sequencer.tracks.map(\.lengthInSeconds).max() ?? 0
        guard length > 0 else { throw ConvertError(.unsupportedInput, "“\(midi.lastPathComponent)” has no notes to play.") }
        sequencer.prepareToPlay()
        try sequencer.start()
        defer { sequencer.stop() }

        let output = try AVAudioFile(
            forWriting: wav,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let total = AVAudioFramePosition((length + tail) * rate)
        while engine.manualRenderingSampleTime < total {
            let frames = AVAudioFrameCount(min(4096, total - engine.manualRenderingSampleTime))
            guard try engine.renderOffline(frames, to: buffer) == .success else {
                throw ConvertError(.internal, "The MIDI renderer stopped early.")
            }
            try output.write(from: buffer)
            progress(Double(engine.manualRenderingSampleTime) / Double(total))
        }
    }

    private static func load(_ sequencer: AVAudioSequencer, _ url: URL) throws {
        do { try sequencer.load(from: url, options: []) } catch {
            throw ConvertError(
                .corruptInput, "“\(url.lastPathComponent)” isn't a MIDI file Folio can read.", hint: error.localizedDescription)
        }
    }
}
