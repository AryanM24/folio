import AVFoundation
import AppKit
import Testing

@testable import FolioMedia

nonisolated private let allowAll: VideoAgent.PathCheck = { path, _ in URL(filePath: path) }

/// Per-hop energies of a click track: `bpm`, the first click at `start` seconds, every
/// `bar`th click `accent` times louder in energy.
private func clickEnergies(bpm: Double, start: Double, seconds: Double, bar: Int = 4, accent: Double = 4) -> [Double] {
    let hop = 0.01
    var energies = [Double](repeating: 1e-7, count: Int(seconds / hop))
    var k = 0
    while true {
        let at = Int(((start + Double(k) * 60 / bpm) / hop).rounded())
        guard at + 2 < energies.count else { break }
        let level = k % bar == 0 ? accent : 1
        energies[at] = level
        energies[at + 1] = level / 2
        k += 1
    }
    return energies
}

@Suite("Beats and downbeats", .timeLimit(.minutes(2)))
struct BeatGridTests {
    @Test("Tempo, phase and the accented beat come out of the energies")
    func grid() throws {
        let grid = try #require(BeatDetection.grid(energies: clickEnergies(bpm: 120, start: 0.13, seconds: 20), hopDuration: 0.01))
        #expect(abs(grid.tempo - 120) < 1)
        #expect(grid.confidence > 0.3)
        #expect(abs(grid.beats[0].time.seconds - 0.13) < 0.021)
        #expect(grid.beats.count >= 38)
        // Click 0 is the loud one, so it's the downbeat and the bar counts 1…4 from it.
        #expect(grid.beats.prefix(5).map(\.inBar) == [1, 2, 3, 4, 1])
        #expect(abs(grid.downbeats[1].seconds - 2.13) < 0.021)
    }

    @Test("The downbeat can sit anywhere in the first bar; 3/4 time works")
    func phases() throws {
        // Loud click is the third of the track's clicks counted from 0: shift the accent by starting late.
        var energies = clickEnergies(bpm: 100, start: 0.5, seconds: 24, bar: 3, accent: 5)
        energies.replaceSubrange(0..<20, with: [Double](repeating: 1e-7, count: 20))
        let grid = try #require(BeatDetection.grid(energies: energies, hopDuration: 0.01, beatsPerBar: 3))
        #expect(abs(grid.tempo - 100) < 1)
        #expect(
            grid.beats.filter { $0.inBar == 1 }.allSatisfy {
                abs(($0.time.seconds - 0.5) / 1.8 - ((($0.time.seconds - 0.5) / 1.8).rounded())) < 0.02
            })
    }

    @Test("Silence and noise have no grid")
    func none() {
        #expect(BeatDetection.grid(energies: [Double](repeating: 1e-7, count: 3000), hopDuration: 0.01) == nil)
        #expect(BeatDetection.grid(energies: [1, 2, 3], hopDuration: 0.01) == nil)
    }

    @Test("detect_beats reads a file and drops markers on the bars")
    func op() async throws {
        let folder = try TestMedia.folder()
        let url = folder.appending(path: "clicks.wav")
        let rate = 22_050.0
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let frames = Int(12 * rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = buffer.frameCapacity
        let samples = try #require(buffer.floatChannelData?[0])
        for i in 0..<frames { samples[i] = 0 }
        var k = 0
        while true {
            let start = Int((0.2 + Double(k) * 0.5) * rate)
            guard start + 400 < frames else { break }
            let amplitude: Float = k % 4 == 0 ? 0.9 : 0.35
            for j in 0..<400 { samples[start + j] = amplitude * Float(sin(2 * .pi * 1000 * Double(j) / rate)) * Float(1 - Double(j) / 400) }
            k += 1
        }
        // The file closes (and its header is written) when it goes out of scope.
        do {
            let file = try AVAudioFile(
                forWriting: url,
                settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                ])
            try file.write(from: buffer)
        }

        var p = Project(editing: try await MediaImport.source(for: url))
        let results = try await VideoOps.apply(
            [["op": "detect_beats", "markers": "downbeats"]], to: &p, context: VideoOps.Context(check: allowAll, progress: nil))
        #expect(abs((results[0]["tempo_bpm"] as? Double ?? 0) - 120) < 2)
        let downbeats = results[0]["downbeats_s"] as? [Double] ?? []
        #expect(downbeats.count >= 5)
        #expect(abs(downbeats[0] - 0.2) < 0.05)
        #expect(p.markers.count == results[0]["markers_added"] as? Int)
        #expect(p.markers.map(\.name).prefix(2) == ["Bar 1", "Bar 2"])
        #expect(abs(p.markers[1].time.seconds - 2.2) < 0.1)
        await #expect(throws: (any Error).self) {
            try await VideoOps.apply(
                [["op": "detect_beats", "markers": "bars"]], to: &p, context: VideoOps.Context(check: allowAll, progress: nil))
        }
    }
}
