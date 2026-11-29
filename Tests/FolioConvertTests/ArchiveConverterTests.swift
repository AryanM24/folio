import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import Testing

@testable import FolioConvert

/// Archives through the system libarchive. Every fixture is written at test time, except one 87-byte RAR4
/// (Homebrew’s BSD-licensed cask test fixture `container.rar`), since nothing on macOS writes RAR.
@Suite("Archives", .timeLimit(.minutes(2)))
struct ArchiveConverterTests {
    static let rar = Data(
        base64Encoded:
            "UmFyIRoHAM+QcwAADQAAAAAAAABbn3QgkCsAEQAAABEAAAAD4oZFw/AVFEkdMAkA7YEAAGNvbnRhaW5lcgDAIyEvYmluL3NoCmV4aXQgMArEPXsAQAcA")!

    /// A fresh, empty folder; removed by the caller.
    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "folio-archive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A small tree: two files (one in a folder with a non-ASCII name), an empty folder, and Finder junk.
    static func tree(in root: URL) throws -> URL {
        let project = root.appending(path: "project")
        let fm = FileManager.default
        try fm.createDirectory(at: project.appending(path: "café/empty"), withIntermediateDirectories: true)
        try Data("hello\n".utf8).write(to: project.appending(path: "readme.txt"))
        try Data((0..<5000).map { UInt8($0 % 251) }).write(to: project.appending(path: "café/naïve.bin"))
        try Data("junk".utf8).write(to: project.appending(path: ".DS_Store"))
        return project
    }

    /// path → bytes for every regular file under `root`.
    static func files(under root: URL) -> [String: Data] {
        var result: [String: Data] = [:]
        let base = root.standardizedFileURL.pathComponents.count
        for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects ?? []
        where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            result[url.standardizedFileURL.pathComponents.dropFirst(base).joined(separator: "/")] = try? Data(contentsOf: url)
        }
        return result
    }

    @Test(
        "Every writable format is created and read back, leaving out .DS_Store",
        arguments: [Format.zip, .tar, .tgz, .tbz, .txz, .sevenZip, .iso, .cpio, .xar])
    func createsAndReadsBack(_ format: Format) throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = try Self.tree(in: root)
        let archive = root.appending(path: "out.\(format.fileExtension)")
        try LibArchive.create([project], to: archive, format: format)

        let listing = try LibArchive.list(archive)
        let names = Set(listing.entries.filter { $0.kind == .file }.map(\.path))
        #expect(names == ["project/readme.txt", "project/café/naïve.bin"])
        #expect(listing.entries.contains { $0.path == "project/café/empty" && $0.kind == .directory })

        let out = root.appending(path: "x")
        try LibArchive.extract(archive, to: out)
        #expect(Self.files(under: out) == Self.files(under: root).filter { $0.key.hasPrefix("project/") && !$0.key.hasSuffix(".DS_Store") })
    }

    @Test("A single gz, bz2 or xz stream holds one file and extracts to it", arguments: [Format.gz, .bz2, .xz])
    func singleStreams(_ format: Format) throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "notes.txt")
        try Data(String(repeating: "plain text, mtree must not claim it\n", count: 50).utf8).write(to: file)
        let archive = root.appending(path: "notes.txt.\(format.fileExtension)")
        try LibArchive.create([file], to: archive, format: format)
        let listing = try LibArchive.list(archive)
        #expect(listing.entries.map(\.path) == ["notes.txt"])
        let out = root.appending(path: "x")
        try LibArchive.extract(archive, to: out)
        #expect(try Data(contentsOf: out.appending(path: "notes.txt")) == Data(contentsOf: file))
        #expect(throws: ConvertError.self) { try LibArchive.create([file, file], to: archive, format: format) }
    }

    @Test("zip → 7z → xar → tar.xz → zip keeps names, sizes and bytes")
    func roundTrip() async throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = try Self.tree(in: root)
        var current = root.appending(path: "project.zip")
        try LibArchive.create([project], to: current, format: .zip)
        let original = try LibArchive.list(current).entries.filter { $0.kind == .file }.map { [$0.path: $0.size] }

        for target in [Format.sevenZip, .xar, .txz, .zip] {
            let report = await Engine.run(ConvertRequest(inputs: [current], target: target, quality: .lossless))
            let result = try #require(report.results.first)
            #expect(result.status == .ok, "\(target): \(result.error?.message ?? "")")
            #expect(result.fidelity == .lossless)
            #expect(result.verification?.passed == true)
            current = URL(fileURLWithPath: try #require(result.output))
            #expect(Format.detect(current) == target)
        }
        #expect(try LibArchive.list(current).entries.filter { $0.kind == .file }.map { [$0.path: $0.size] } == original)
        let out = root.appending(path: "x")
        try LibArchive.extract(current, to: out)
        #expect(Self.files(under: out) == Self.files(under: root).filter { $0.key.hasPrefix("project/") && !$0.key.hasSuffix(".DS_Store") })
    }

    @Test("Targets: containers convert to each other, compress only where it can shrink, rar is read-only")
    func targets() {
        let zip = ArchiveConverter.targets(from: .zip).map(\.to)
        #expect(Set(zip) == [.zip, .tar, .tgz, .tbz, .txz, .sevenZip, .iso, .cpio, .xar])
        #expect(!ArchiveConverter.targets(from: .tar).map(\.to).contains(.tar))
        #expect(!ArchiveConverter.targets(from: .rar).map(\.to).contains(.rar))
        #expect(ArchiveConverter.targets(from: .gz).map(\.to).contains(.xz))
        #expect(!ArchiveConverter.targets(from: .zip).map(\.to).contains(.gz))
        #expect(ArchiveConverter.targets(from: .zip).allSatisfy { $0.losslessAvailable && $0.fidelity == .lossless })
    }

    @Test("A RAR4 lists and extracts, and converts to zip")
    func rar() async throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "container.rar")
        try Self.rar.write(to: url)
        let listing = try LibArchive.list(url)
        #expect(listing.entries.map(\.path) == ["container"])
        #expect(listing.entries.first?.size == 17)
        try LibArchive.extract(url, to: root.appending(path: "x"))
        #expect(try String(contentsOf: root.appending(path: "x/container"), encoding: .utf8) == "#!/bin/sh\nexit 0\n")

        let info = await Engine.inspect(url)
        #expect(info.meta["entries"] == .int(1))
        #expect(info.meta["encrypted"] == .bool(false))
        let result = try #require(await Engine.run(ConvertRequest(inputs: [url], target: .zip)).results.first)
        #expect(result.status == .ok)
        let text = try await Engine.extract(url)
        #expect(text.contains("container"))
    }

    @Test("A broken archive fails with CORRUPT_INPUT and leaves nothing behind")
    func corrupt() async throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appending(path: "broken.tar.gz")
        try Data("not an archive".utf8).write(to: input)
        let result = try #require(await Engine.run(ConvertRequest(inputs: [input], target: .zip)).results.first)
        #expect(result.error?.code == .corruptInput)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["broken.tar.gz"])
    }

    // MARK: Safety (research §3.3)

    @Test("A malicious tar extracts nothing outside the destination: no ../, no absolute paths, no escaping links")
    func traversal() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let outside = root.appending(path: "outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let payload = root.appending(path: "payload.txt")
        try Data("pwned".utf8).write(to: payload)
        let escape = root.appending(path: "escape")
        try fm.createSymbolicLink(atPath: escape.path, withDestinationPath: outside.path)
        let sneaky = root.appending(path: "sneaky")
        try fm.createSymbolicLink(atPath: sneaky.path, withDestinationPath: "../outside")
        let inside = root.appending(path: "inside")
        try fm.createSymbolicLink(atPath: inside.path, withDestinationPath: "ok.txt")
        let absolute = "/tmp/folio-absolute-\(UUID().uuidString).txt"

        let tar = root.appending(path: "evil.tar")
        let writer = try LibArchive.Writer(tar, format: .tar, level: .normal)
        try writer.add(payload, as: "ok.txt")
        try writer.add(payload, as: "../evil.txt")
        try writer.add(payload, as: "a/../../evil2.txt")
        try writer.add(payload, as: absolute)
        try writer.add(escape, as: "escape")
        try writer.add(payload, as: "escape/pwned.txt")
        try writer.add(sneaky, as: "sneaky")
        try writer.add(payload, as: "sneaky/pwned.txt")
        try writer.add(inside, as: "inside")
        try writer.close()

        let destination = root.appending(path: "dest")
        let report = try LibArchive.extract(tar, to: destination)
        #expect(!fm.fileExists(atPath: root.appending(path: "evil.txt").path))
        #expect(!fm.fileExists(atPath: root.appending(path: "evil2.txt").path))
        #expect(!fm.fileExists(atPath: absolute))
        #expect(try fm.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(report.skipped.contains("../evil.txt"))
        #expect(report.skipped.contains("escape") && report.skipped.contains("sneaky"))
        #expect(try fm.destinationOfSymbolicLink(atPath: destination.appending(path: "inside").path) == "ok.txt")
        #expect(fm.fileExists(atPath: destination.appending(path: "ok.txt").path))
    }

    @Test("A 10 MB gzip that expands to 10 GB stops at the cap and the default cap is far below it")
    func bomb() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let zeros = root.appending(path: "zeros")
        try Data(count: 16 << 20).write(to: zeros)
        let member = root.appending(path: "member.gz")
        try LibArchive.create([zeros], to: member, format: .gz, level: .max)
        try FileManager.default.removeItem(at: zeros)
        // Concatenated gzip members are one valid stream: 640 × 16 MB = 10 GB of zeros.
        let one = try Data(contentsOf: member)
        let bomb = root.appending(path: "bomb.gz")
        try Data((0..<640).map { _ in one }.joined()).write(to: bomb)
        #expect(Engine.fileSize(bomb) < 12 << 20)
        #expect(LibArchive.Limits.default(for: bomb).maxBytes < 10 << 30)

        let destination = root.appending(path: "dest")
        #expect {
            try LibArchive.extract(bomb, to: destination, limits: .init(maxBytes: 64 << 20))
        } throws: { ($0 as? ConvertError)?.code == .tooLarge }
        #expect(Engine.directorySize(destination) <= 64 << 20)
    }

    @Test("Too many entries stop with TOO_LARGE")
    func entryCap() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = try Self.tree(in: root)
        let zip = root.appending(path: "p.zip")
        try LibArchive.create([project], to: zip, format: .zip)
        #expect {
            try LibArchive.extract(zip, to: root.appending(path: "x"), limits: .init(maxBytes: 1 << 30, maxEntries: 2))
        } throws: { ($0 as? ConvertError)?.code == .tooLarge }
    }

    @Test("A password-protected zip fails with ENCRYPTED, and extracts only with its password")
    func encrypted() async throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("secret\n".utf8).write(to: root.appending(path: "secret.txt"))
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = root
        zip.arguments = ["-q", "-P", "hunter2", "locked.zip", "secret.txt"]
        try zip.run()
        zip.waitUntilExit()
        let locked = root.appending(path: "locked.zip")

        #expect(try LibArchive.list(locked).isEncrypted)
        #expect {
            try LibArchive.extract(locked, to: root.appending(path: "x"))
        } throws: { ($0 as? ConvertError)?.code == .encrypted }
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "x/secret.txt").path))
        let result = try #require(await Engine.run(ConvertRequest(inputs: [locked], target: .sevenZip)).results.first)
        #expect(result.error?.code == .encrypted)

        try LibArchive.extract(locked, to: root.appending(path: "y"), password: "hunter2")
        #expect(try String(contentsOf: root.appending(path: "y/secret.txt"), encoding: .utf8) == "secret\n")
    }

    @Test("safePath and isSafeLink")
    func pathRules() {
        #expect(LibArchive.safePath("./a/./b/") == "a/b")
        #expect(LibArchive.safePath("a/../b") == nil)
        #expect(LibArchive.safePath("/etc/passwd") == nil)
        #expect(LibArchive.safePath("") == nil)
        #expect(LibArchive.isSafeLink("sub/file"))
        #expect(!LibArchive.isSafeLink("../x"))
        #expect(!LibArchive.isSafeLink("/etc"))
    }
}
