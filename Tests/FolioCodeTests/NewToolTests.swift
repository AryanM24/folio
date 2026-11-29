import AppKit  // Not Foundation: the Command Line Tools lack its Testing overlay.
import Testing

@testable import FolioCode

@Suite("Minify and checksum tools")
struct NewCodeToolTests {
    private func file(_ name: String, _ text: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "FolioNewTools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func minifyJSONStripsWhitespace() async throws {
        let input = try file("data.json", "{\n  \"a\": [1, 2],\n  \"b\": true\n}\n")
        let outputs = try await CodeTools.minifyJSON.run([input], [:])
        #expect(outputs.first?.lastPathComponent == "data (minified).json")
        let text = try String(contentsOf: try #require(outputs.first), encoding: .utf8)
        #expect(text == #"{"a":[1,2],"b":true}"#)
    }

    @Test func minifyJSONRejectsInvalidJSON() async throws {
        let input = try file("bad.json", "{ nope")
        await #expect(throws: (any Error).self) { try await CodeTools.minifyJSON.run([input], [:]) }
    }

    @Test func checksumMatchesShasum() async throws {
        let input = try file("hello.txt", "hello\n")
        let outputs = try await CodeTools.checksum.run([input], [:])
        #expect(outputs.first?.lastPathComponent == "hello.txt.sha256")
        let text = try String(contentsOf: try #require(outputs.first), encoding: .utf8)
        // `printf 'hello\n' | shasum -a 256`
        #expect(text == "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03  hello.txt\n")
    }

    @Test func checksumOfSeveralFilesWritesOneList() async throws {
        let a = try file("a.txt", "a")
        let b = a.deletingLastPathComponent().appending(path: "b.txt")
        try Data("b".utf8).write(to: b)
        let outputs = try await CodeTools.checksum.run([a, b], [:])
        #expect(outputs.first?.lastPathComponent == "SHA256SUMS.txt")
        let lines = try String(contentsOf: try #require(outputs.first), encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].hasSuffix("  a.txt") && lines[1].hasSuffix("  b.txt"))
    }
}
