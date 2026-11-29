import CryptoKit
public import Foundation

/// Opt-in setup for Tectonic (MIT licensed), for Macs with no TeX installed.
///
/// Folio makes no network requests on its own except the daily update check, so this only
/// runs after the person agrees to a prompt that says what is fetched and from where. The
/// archive is pinned by version and SHA-256 and unpacked into Folio's Application Support.
public nonisolated enum TectonicInstaller {
    public static let version = "0.17.0"
    /// Shown in the prompt, word for word what we fetch.
    public static let host = "github.com/tectonic-typesetting/tectonic"
    /// Where Tectonic itself downloads LaTeX packages from on first use.
    public static let bundleHost = "relay.fullyjustified.net"
    public static let approximateSize = "22 MB"

    struct Asset {
        let url: URL
        let sha256: String
    }

    static var asset: Asset {
        #if arch(arm64)
            Asset(
                url: URL(
                    string:
                        "https://github.com/tectonic-typesetting/tectonic/releases/download/tectonic%400.17.0/tectonic-0.17.0-aarch64-apple-darwin.tar.gz"
                )!,
                sha256: "a3f1cac7c5678f01661a92212f58480ae3b0634115d880dbc59e2953ded45667")
        #else
            Asset(
                url: URL(
                    string:
                        "https://github.com/tectonic-typesetting/tectonic/releases/download/tectonic%400.17.0/tectonic-0.17.0-x86_64-apple-darwin.tar.gz"
                )!,
                sha256: "7c90ef5b6ddb1eb1937e4337add5237b79338e4b9676459fa91187d24d6cdf80")
        #endif
    }

    public static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(
            path: "Folio/Tectonic", directoryHint: .isDirectory)
    }
    public static var binary: URL { folder.appending(path: "tectonic") }
    public static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: binary.path) }

    public struct InstallError: LocalizedError {
        public var errorDescription: String?
    }

    /// Downloads, verifies and unpacks Tectonic. Returns the engine.
    public static func install() async throws -> TeXEngine {
        let asset = asset
        let (download, response) = try await URLSession.shared.download(from: asset.url)
        defer { try? FileManager.default.removeItem(at: download) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw InstallError(errorDescription: "GitHub didn’t return the Tectonic download. Try again later.")
        }
        let data = try Data(contentsOf: download, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == asset.sha256 else {
            throw InstallError(errorDescription: "The download didn’t match the expected checksum, so Folio didn’t install it.")
        }
        let staging = FileManager.default.temporaryDirectory.appending(path: "folio-tectonic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let tar = try await ProcessRunner.run(
            URL(filePath: "/usr/bin/tar"), arguments: ["-xzf", download.path, "-C", staging.path], in: staging, timeout: .seconds(60))
        let unpacked = staging.appending(path: "tectonic")
        guard tar.status == 0, FileManager.default.fileExists(atPath: unpacked.path) else {
            throw InstallError(errorDescription: "The Tectonic archive couldn’t be unpacked.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: binary)
        try FileManager.default.moveItem(at: unpacked, to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        return TeXEngine(kind: .tectonic, executable: binary)
    }

    public static func uninstall() throws {
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }
}
