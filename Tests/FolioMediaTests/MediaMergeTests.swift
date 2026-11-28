import AVFoundation  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioKit
import Testing

@testable import FolioMedia

/// `media.merge`: the sample-copy fast path when formats match, one re-encode when they don't.
@Suite("Merge media", .timeLimit(.minutes(2)))
struct MediaMergeTests {
    /// Each generated clip in its own folder (they share a file name).
    private func clip(width: Int = 128, height: Int = 64) async throws -> URL {
        try await TestMedia.video(in: try TestMedia.folder(), width: width, height: height)
    }

    private func cleanUp(_ urls: [URL]) {
        for url in urls { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    @Test func matchingClipsAreCopiedNotReencoded() async throws {
        let a = try await clip()
        let b = try await clip()
        defer { cleanUp([a, b]) }
        // A file already called Merged.mov is never replaced.
        let taken = a.deletingLastPathComponent().appending(path: "Merged.mov")
        try Data("keep".utf8).write(to: taken)

        let (out, method) = try await MediaMerge.merge([a, b])
        #expect(method == .passthrough)
        #expect(out.lastPathComponent == "Merged 2.mov")
        #expect(try Data(contentsOf: taken) == Data("keep".utf8))
        let asset = AVURLAsset(url: out)
        #expect(abs(try await asset.load(.duration).seconds - 4) < 0.05)
        let format = try await asset.loadTracks(withMediaType: .video)[0].load(.formatDescriptions)[0]
        let source = try await AVURLAsset(url: a).loadTracks(withMediaType: .video)[0].load(.formatDescriptions)[0]
        #expect(CMFormatDescriptionEqual(format, otherFormatDescription: source))
    }

    @Test func differentSizesAreReencodedOntoTheFirstCanvas() async throws {
        let a = try await clip()
        let b = try await clip(width: 64, height: 64)
        defer { cleanUp([a, b]) }
        let (out, method) = try await MediaMerge.merge([a, b])
        #expect(method == .reencode)
        #expect(out.pathExtension == "mp4")
        let asset = AVURLAsset(url: out)
        #expect(abs(try await asset.load(.duration).seconds - 4) < 0.1)
        let size = try await asset.loadTracks(withMediaType: .video)[0].load(.naturalSize)
        #expect(size == CGSize(width: 128, height: 64))
    }

    @Test func soundsJoinIntoAnM4A() async throws {
        let a = try TestMedia.tone(in: try TestMedia.folder())
        let b = try TestMedia.tone(in: try TestMedia.folder(), seconds: 2)
        defer { cleanUp([a, b]) }
        let (out, method) = try await MediaMerge.merge([a, b])
        #expect(method == .reencode)  // WAV in, AAC out
        #expect(out.pathExtension == "m4a")
        let asset = AVURLAsset(url: out)
        #expect(abs(try await asset.load(.duration).seconds - 3) < 0.1)
        #expect(try await asset.loadTracks(withMediaType: .video).isEmpty)
    }

    @Test func refusesVideoMixedWithSound() async throws {
        let a = try await clip()
        let b = try TestMedia.tone(in: try TestMedia.folder())
        defer { cleanUp([a, b]) }
        await #expect(throws: FolioError.self) { try await MediaMerge.merge([a, b]) }
        await #expect(throws: FolioError.self) { try await MediaMerge.merge([a]) }
    }

    @Test func toolWritesOneFileAndLeavesInputs() async throws {
        let a = try await clip()
        let b = try await clip()
        defer { cleanUp([a, b]) }
        let before = try Data(contentsOf: a)
        let outputs = try await MediaTools.merge.run([a, b], [:])
        #expect(outputs.count == 1)
        #expect(try Data(contentsOf: a) == before)
        #expect(MediaTools.merge.minimumInputs == 2)
    }
}
