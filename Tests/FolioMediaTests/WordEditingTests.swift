import AVFoundation
import AppKit
import Testing

@testable import FolioMedia

nonisolated private let allowAll: VideoAgent.PathCheck = { path, _ in URL(filePath: path) }

private func tw(_ text: String, _ start: Double, _ end: Double? = nil) -> TimelineWord {
    let range = TimeRange(start: Time(seconds: start), end: Time(seconds: end ?? start + 0.3))
    return TimelineWord(text: text, range: range, source: SourceID(), sourceRange: range)
}

private func line(_ texts: [String], gap: Double = 0.1) -> [TimelineWord] {
    var t = 0.0
    return texts.map { text in
        defer { t += 0.3 + gap }
        return tw(text, t)
    }
}

@Suite("Repeated words", .timeLimit(.minutes(1)))
struct RepeatedWordsTests {
    @Test("A stutter keeps the last copy; phrases repeat as a whole")
    func stutters() {
        #expect(RepeatedWords.find(in: line(["I", "I", "think", "we", "should", "we", "should", "go"])) == [0, 3, 4])
        #expect(RepeatedWords.find(in: line(["it", "it", "it", "works"])) == [0, 1])
        #expect(RepeatedWords.find(in: line(["the", "plan", "is", "to", "go"])).isEmpty)
    }

    @Test("A sentence end, a long pause and an emphatic double are not stutters")
    func notStutters() {
        #expect(RepeatedWords.find(in: line(["Go.", "Go", "home"])).isEmpty)
        #expect(RepeatedWords.find(in: line(["that", "that"], gap: 1.5)).isEmpty)
        #expect(RepeatedWords.find(in: line(["very", "very", "good"])).isEmpty)
        #expect(RepeatedWords.find(in: line(["very", "very", "good"]), keepEmphatic: false) == [0])
        #expect(RepeatedWords.find(in: line(["Well,", "well"])) == [0])
    }

    @Test("Word indices and ranges are clamped and reported")
    func selection() throws {
        let r = try WordSelection.resolve([1, [4, 6], [8, 100], -3, 500], count: 10)
        #expect(r.selected == [1, 4, 5, 6, 8, 9])
        #expect(r.ignored == [100, -3, 500])
        #expect(throws: (any Error).self) { try WordSelection.resolve(["x"], count: 3) }
        #expect(throws: (any Error).self) { try WordSelection.resolve([1.5], count: 3) }
        #expect(throws: (any Error).self) { try WordSelection.resolve([[1, 2, 3]], count: 3) }
    }
}

/// A talking clip (10 s, with sound) on V1, a transcript, and music on its own track.
private func talk(music: Bool = true, duck: Bool = true) -> (project: Project, music: ClipID?) {
    var speech = MediaSource(name: "talk.mov", kind: .video, duration: Time(seconds: 10), frameRate: .fps30, hasAudio: true)
    speech.width = 128
    speech.height = 64
    var p = Project(editing: speech)
    let texts = ["so", "um", "I", "I", "think", "we", "should", "uh", "go", "now"]
    p.setTranscript(
        Transcript(
            sourceID: speech.id, locale: "en-US",
            words: texts.enumerated().map { i, t in
                Word(text: t, range: TimeRange(start: Time(seconds: Double(i)), end: Time(seconds: Double(i) + 0.8)))
            }))
    guard music else { return (p, nil) }
    let bed = MediaSource(name: "bed.m4a", kind: .audio, duration: Time(seconds: 10), hasAudio: true)
    p.sources.append(bed)
    let track = p.addTrack(.audio, name: "Music")
    if duck, let i = p.trackIndex(track) { p.tracks[i].ducking = Ducking() }
    let id = try! p.append([Clip(source: bed, frameRate: p.frameRate)], track: track)[0]
    return (p, id)
}

@discardableResult
nonisolated private func run(_ p: inout Project, _ ops: [[String: Any]]) async throws -> [[String: Any]] {
    let results = try await VideoOps.apply(ops, to: &p, context: VideoOps.Context(check: allowAll, progress: nil))
    #expect(p.problems.isEmpty)
    return results
}

@Suite("remove_words", .timeLimit(.minutes(1)))
struct RemoveWordsTests {
    @Test("Explicit indices and ranges cut those words and leave music whole")
    func indices() async throws {
        var (p, music) = talk()
        let before = p.duration
        let r = try await run(&p, [["op": "remove_words", "words": [1, [7, 7]], "padding_s": 0]])
        #expect(r[0]["removed_words"] as? Int == 2)
        #expect(p.tracks[0].end.seconds < before.seconds - 1.2)
        #expect(p.clip(music!)?.duration == before)
        #expect(r[0]["left_alone"] as? [String] == ["Music"])
        #expect(p.timelineWords().map(\.text) == ["so", "I", "I", "think", "we", "should", "go", "now"])
    }

    @Test("Modes find fillers and repeats; matches take exact words")
    func modes() async throws {
        var (p, _) = talk(music: false)
        try await run(&p, [["op": "remove_words", "mode": "both"]])
        #expect(p.timelineWords().map(\.text) == ["so", "I", "think", "we", "should", "go", "now"])

        var (q, _) = talk(music: false)
        try await run(&q, [["op": "remove_words", "matches": ["Um", "go"]]])
        #expect(q.timelineWords().map(\.text) == ["so", "I", "I", "think", "we", "should", "uh", "now"])
    }

    @Test("Arguments are checked")
    func errors() async throws {
        var (p, _) = talk(music: false)
        await #expect(throws: (any Error).self) { try await run(&p, [["op": "remove_words"]]) }
        await #expect(throws: (any Error).self) { try await run(&p, [["op": "remove_words", "words": [99]]]) }
        await #expect(throws: (any Error).self) { try await run(&p, [["op": "remove_words", "mode": "loud"]]) }
        await #expect(throws: (any Error).self) { try await run(&p, [["op": "remove_words", "matches": ["zebra"]]]) }
    }

    @Test("The transcript tool pages the played words with their indices")
    func transcript() async throws {
        let (p, _) = talk(music: false)
        let folder = try TestMedia.folder()
        let url = folder.appending(path: "t.folio-video")
        try VideoAgent.save(p, to: url)
        let data = try await VideoAgent.timelineTranscript(
            url, request: try JSONSerialization.data(withJSONObject: ["limit": 4, "offset": 2]), check: allowAll)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let words = try #require(json["words"] as? [[String: Any]])
        #expect(words.map { $0["i"] as? Int } == [2, 3, 4, 5])
        #expect(words[0]["text"] as? String == "I")
        #expect(json["next_offset"] as? Int == 6)
        #expect(json["word_count"] as? Int == 10)
    }
}

@Suite("Music-safe cuts", .timeLimit(.minutes(2)))
struct MusicSafeCutTests {
    /// A mono WAV: tone, silence, tone.
    private func gappy(in folder: URL) throws -> URL {
        let url = folder.appending(path: "gappy.wav")
        let rate = 44_100.0
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let frames = Int(3.5 * rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = buffer.frameCapacity
        let samples = try #require(buffer.floatChannelData?[0])
        for i in 0..<frames {
            let t = Double(i) / rate
            samples[i] = (t < 1 || t >= 2.5) ? 0.5 * Float(sin(2 * .pi * 440 * t)) : 0
        }
        let file = try AVAudioFile(
            forWriting: url,
            settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
        try file.write(from: buffer)
        return url
    }

    @Test("remove_silence cuts the dialogue and leaves ducked music and effects whole")
    func silence() async throws {
        let folder = try TestMedia.folder()
        let speech = try await MediaImport.source(for: try gappy(in: folder))
        let tone = try await MediaImport.source(for: try TestMedia.tone(in: folder, seconds: 3.5))
        var p = Project(editing: speech)
        p.sources.append(tone)
        let music = p.addTrack(.audio, name: "Music")
        p.tracks[p.trackIndex(music)!].ducking = Ducking()
        p.tracks[p.trackIndex(music)!].isSyncLocked = true
        let musicClip = try p.append([Clip(source: tone, frameRate: p.frameRate)], track: music)[0]
        let sfx = p.addTrack(.audio, name: "SFX")
        let sfxClip = try p.append([Clip(source: tone, frameRate: p.frameRate)], track: sfx)[0]
        #expect(p.bedTracks == [music, sfx])
        let before = p.duration

        let r = try await run(&p, [["op": "remove_silence", "min_s": 0.5, "padding_s": 0.1]])
        #expect((r[0]["removed_s"] as? Double ?? 0) > 1)
        #expect(p.tracks[1].end < before)
        #expect(p.clip(musicClip)?.duration == before)
        #expect(p.clip(sfxClip)?.duration == before)
        #expect(Set(r[0]["left_alone"] as? [String] ?? []) == ["Music", "SFX"])
    }
}
