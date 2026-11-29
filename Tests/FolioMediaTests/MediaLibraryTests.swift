import AVFoundation
import AppKit
import Testing

@testable import FolioMedia

nonisolated private let allowAll: VideoAgent.PathCheck = { path, _ in URL(filePath: path) }

@discardableResult
nonisolated private func run(_ p: inout Project, _ ops: [[String: Any]]) async throws -> [[String: Any]] {
    let results = try await VideoOps.apply(ops, to: &p, context: VideoOps.Context(check: allowAll, progress: nil))
    #expect(p.problems.isEmpty)
    return results
}

private func twoSources() -> Project {
    var p = Project()
    p.sources = [
        MediaSource(name: "a.mov", kind: .video, duration: Time(seconds: 5), frameRate: .fps30, hasAudio: true),
        MediaSource(name: "b.wav", kind: .audio, duration: Time(seconds: 5), hasAudio: true),
    ]
    return p
}

@Suite("Media folders and organising", .timeLimit(.minutes(1)))
struct MediaFolderTests {
    @Test("Folders nest, rename, move and delete without losing their contents")
    func folders() throws {
        var p = twoSources()
        let a = try p.addFolder("Interviews")
        let b = try p.addFolder("Day 1", in: a)
        try p.moveSources([p.sources[0].id], to: b)
        #expect(p.folderPath(b) == "Interviews/Day 1")
        #expect(p.folder(matching: "interviews/day 1") == b)
        #expect(p.folder(matching: "Interviews/Day 2") == nil)
        #expect(p.folderTree(a) == [a, b])
        #expect(throws: EditError.self) { try p.addFolder("interviews") }
        #expect(throws: EditError.self) { try p.addFolder("a/b") }
        #expect(throws: EditError.self) { try p.moveFolder(a, to: b) }
        try p.renameFolder(b, to: "Day One")
        try p.deleteFolder(a)
        // The sub-folder moves up to the top level, the source stays in it.
        #expect(p.folders.map(\.name) == ["Day One"])
        #expect(p.folders[0].parent == nil)
        #expect(p.sources[0].folder == b)
        try p.deleteFolder(b)
        #expect(p.mediaFolders == nil)
        #expect(p.sources[0].folder == nil)
    }

    @Test("Names, ratings and tags are checked")
    func details() throws {
        var p = twoSources()
        let id = p.sources[0].id
        try p.renameSource(id, to: "  Opening shot ")
        #expect(p.sources[0].name == "Opening shot")
        #expect(throws: EditError.self) { try p.renameSource(id, to: " ") }
        try p.rateSource(id, 4)
        #expect(p.sources[0].rating == 4)
        try p.rateSource(id, 0)
        #expect(p.sources[0].rating == nil)
        #expect(throws: EditError.self) { try p.rateSource(id, 9) }
        try p.tagSource(id, add: ["B-Roll", "sunny", "b-roll"])
        #expect(p.sources[0].tags == ["b-roll", "sunny"])
        try p.tagSource(id, remove: ["SUNNY"])
        #expect(p.sources[0].tags == ["b-roll"])
        try p.tagSource(id, remove: ["b-roll"])
        #expect(p.sources[0].tags == nil)
    }

    @Test("organize_media drives the same edits, and old projects without folders still decode")
    func op() async throws {
        var p = twoSources()
        try await run(
            &p,
            [
                ["op": "organize_media", "action": "create_folder", "name": "Music"],
                ["op": "organize_media", "action": "move", "sources": ["b.wav"], "to": "Music"],
                ["op": "organize_media", "action": "tag", "source": "a.mov", "tags": ["hero"]],
                ["op": "organize_media", "action": "rate", "sources": ["a.mov", "b.wav"], "rating": 5],
                ["op": "organize_media", "action": "rename", "source": "a.mov", "name": "Hero"],
            ])
        #expect(p.sources[1].folder == p.folder(matching: "Music"))
        #expect(p.sources.map(\.rating) == [5, 5])
        #expect(p.sources[0].name == "Hero")
        await #expect(throws: (any Error).self) {
            try await run(&p, [["op": "organize_media", "action": "move", "source": "Hero", "to": "Nope"]])
        }
        await #expect(throws: (any Error).self) { try await run(&p, [["op": "organize_media", "action": "bogus"]]) }

        // A file written before folders existed has none of the new keys.
        var plain = twoSources()
        plain.mediaFolders = nil
        let json = try JSONSerialization.jsonObject(with: try ProjectFile.encode(plain)) as? [String: Any]
        #expect(json?["mediaFolders"] == nil)
        #expect(try ProjectFile.decode(try ProjectFile.encode(plain)).sources.count == 2)
    }

    @Test("import_media brings in a folder, skips links and non-media, and files it in a bin folder")
    func importing() async throws {
        let root = try TestMedia.folder()
        let shoot = root.appending(path: "Shoot Day")
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        let tone = try TestMedia.tone(in: shoot, seconds: 0.5)
        try FileManager.default.copyItem(at: tone, to: shoot.appending(path: "second.wav"))
        try "notes".write(to: shoot.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
        let outside = try TestMedia.folder()
        let secret = try TestMedia.tone(in: outside, seconds: 0.3)
        try FileManager.default.createSymbolicLink(at: shoot.appending(path: "link.wav"), withDestinationURL: secret)

        var p = Project()
        let r = try await run(&p, [["op": "import_media", "paths": [shoot.path], "tags": ["Day1"]]])
        #expect((r[0]["sources"] as? [String])?.count == 2)
        #expect(r[0]["folder"] as? String == "Shoot Day")
        #expect(Set(p.sources.map(\.name)) == ["tone.wav", "second.wav"])
        #expect(p.sources.allSatisfy { $0.folder == p.folder(matching: "Shoot Day") && $0.tags == ["day1"] })

        // Again: nothing is duplicated.
        try await run(&p, [["op": "import_media", "paths": [shoot.path]]])
        #expect(p.sources.count == 2)
        await #expect(throws: (any Error).self) {
            try await run(&p, [["op": "import_media", "paths": [root.appending(path: "none").path]]])
        }
    }
}

@Suite("Media search ranking", .timeLimit(.minutes(1)))
struct MediaSearchTests {
    private func frame(_ t: Double, _ labels: [String: Float] = [:], text: [String] = []) -> MediaIndex.Frame {
        MediaIndex.Frame(time: t, labels: labels, text: text, print: nil)
    }

    @Test("Queries fold plurals and drop filler words")
    func tokens() {
        #expect(MediaSearch.tokens("The dogs on a beach") == ["dog", "beach"])
        #expect(MediaSearch.tokens("boxes and cities") == ["box", "city"])
        #expect(MediaSearch.tokens("glass") == ["glass"])
        #expect(MediaSearch.tokens("  ") == [])
    }

    @Test("Labels count by confidence, picture text counts fully, and scopes switch them")
    func scoring() {
        let f = frame(1, ["hot dog": 0.8, "outdoor": 0.9], text: ["OPEN 24 HOURS"])
        let all: Set<MediaSearch.Scope> = [.visual, .text]
        #expect(MediaSearch.score(f, tokens: ["dog"], scopes: all).0 == 0.800000011920929)
        #expect(MediaSearch.score(f, tokens: ["open"], scopes: all).1 == ["text: \"OPEN 24 HOURS\""])
        #expect(MediaSearch.score(f, tokens: ["open"], scopes: [.visual]).0 == 0)
        #expect(MediaSearch.score(f, tokens: ["dog", "open"], scopes: all).0 > 0.85)
        #expect(MediaSearch.score(f, tokens: ["cat"], scopes: all).0 == 0)
    }

    @Test("Neighbouring matching frames join into one stretch; gaps split them")
    func stretches() {
        // Split up so CI's compiler type-checks it quickly.
        let beachFrames: Set<Int> = [2, 3, 7]
        let none: [String: Float] = [:]
        var frames: [MediaIndex.Frame] = []
        for i in 0..<10 {
            let labels: [String: Float] = beachFrames.contains(i) ? ["beach": 0.7] : none
            frames.append(frame(Double(i * 2) + 1, labels))
        }
        let index = MediaIndex.Index(duration: 20, step: 2, frames: frames)
        let hits = MediaSearch.visualHits(index, tokens: ["beach"], scopes: [.visual])
        let starts: [Double] = hits.map { $0.start }
        let ends: [Double] = hits.map { $0.end }
        #expect(starts == [4, 14])
        #expect(ends == [8, 16])
        #expect(hits[0].score > hits[1].score)
    }

    @Test("Speech: all the words in a window beat one word; the phrase in order beats both")
    func spoken() {
        func w(_ text: String, _ t: Double) -> Word {
            Word(text: text, range: TimeRange(start: Time(seconds: t), end: Time(seconds: t + 0.4)))
        }
        let said = "we went to the beach and then at sunset over the bay we sang".split(separator: " ").enumerated().map {
            w(String($0.element), Double($0.offset))
        }
        let phrase = MediaSearch.spokenHits(said, tokens: MediaSearch.tokens("sunset over the bay"))
        #expect(phrase.count == 1)
        #expect(phrase[0].score >= 1.5)
        #expect(phrase[0].why[0].contains("sunset over the bay"))
        #expect(abs(phrase[0].start - 7.5) < 0.01)
        let both = MediaSearch.spokenHits(said, tokens: ["beach", "bay"])
        #expect(both.first?.score == 1)
        #expect(MediaSearch.spokenHits(said, tokens: ["giraffe"]).isEmpty)
        #expect(MediaSearch.spokenHits([], tokens: ["a"]).isEmpty)
    }
}

@Suite("Footage search with Vision", .timeLimit(.minutes(3)))
struct FootageSearchTests {
    /// A picture of big black words on white.
    private func sign(_ words: String, in folder: URL) throws -> URL {
        let size = NSSize(width: 800, height: 400)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            (words as NSString).draw(
                at: NSPoint(x: 40, y: 140),
                withAttributes: [.font: NSFont.boldSystemFont(ofSize: 110), .foregroundColor: NSColor.black])
            return true
        }
        let url = folder.appending(path: "sign.png")
        let tiff = try #require(image.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: url)
        return url
    }

    @Test("Text on screen is found, and similar frames rank by likeness")
    func ocrAndSimilar() async throws {
        let folder = try TestMedia.folder()
        let url = try sign("HELLO WORLD", in: folder)
        let video = try await TestMedia.video(in: folder, seconds: 3, level: 128)
        var p = Project(editing: try await MediaImport.source(for: video))
        p.sources.append(try await MediaImport.source(for: url))
        let project = folder.appending(path: "s.folio-video")
        try VideoAgent.save(p, to: project)

        let found = try await VideoAgent.searchMedia(
            project: project, request: try JSONSerialization.data(withJSONObject: ["query": "hello", "scopes": ["text"]]), check: allowAll)
        let json = try #require(try JSONSerialization.jsonObject(with: found) as? [String: Any])
        let results = try #require(json["results"] as? [[String: Any]])
        #expect(results.first?["name"] as? String == "sign.png")
        #expect(results.first?["kind"] as? String == "text")
        #expect(json["searched"] as? Int == 2)

        let like = try await VideoAgent.searchMedia(
            project: project, request: try JSONSerialization.data(withJSONObject: ["similar_to": ["path": url.path]]), check: allowAll)
        let likeJSON = try #require(try JSONSerialization.jsonObject(with: like) as? [String: Any])
        let first = try #require((likeJSON["results"] as? [[String: Any]])?.first)
        #expect(first["name"] as? String == "sign.png")

        await #expect(throws: (any Error).self) {
            try await VideoAgent.searchMedia(project: project, request: Data("{}".utf8), check: allowAll)
        }
        let listing = try VideoAgent.mediaListing(project, request: try JSONSerialization.data(withJSONObject: ["kind": "image"]))
        let sources = try #require((try JSONSerialization.jsonObject(with: listing) as? [String: Any])?["sources"] as? [[String: Any]])
        #expect(sources.map { $0["name"] as? String } == ["sign.png"])
    }
}
