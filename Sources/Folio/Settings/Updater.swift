import AppKit
import CryptoKit
import FolioKit
import Security

/// Keeps Folio current from GitHub Releases. Once a day it asks for the latest release,
/// downloads its zip, checks the zip against the release's SHA256SUMS.txt and checks the app
/// inside is signed by the same Developer ID team as this copy. The new app replaces this one
/// when Folio quits, or right away from Folio › Restart to Update.
///
/// Only a signed release updates itself: debug and ad hoc builds never check.
@MainActor @Observable
final class Updater {
    static let shared = Updater()
    static let automaticKey = "update.automatic"
    static let latestURL = URL(string: "https://api.github.com/repos/AryanM24/folio/releases/latest")!
    static let releasesPage = URL(string: "https://github.com/AryanM24/folio/releases/latest")!
    /// Both the running copy and every download must meet this.
    nonisolated static let requirement =
        #"identifier "app.folio.Folio" and anchor apple generic and certificate leaf[subject.OU] = "4UMH3T5AWL""#

    enum State: Equatable {
        case idle, checking, upToDate
        case downloading(String)
        case ready(String)
        case failed(String)
    }

    private(set) var state = State.idle
    /// The verified Folio.app waiting to replace this one.
    private var staged: URL?
    private var loop: Task<Void, Never>?
    private let log = Log.make("Update")

    var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    static var isAutomatic: Bool { UserDefaults.standard.object(forKey: automaticKey) as? Bool ?? true }

    /// A signed release, not running from a read-only translocated copy.
    var canUpdate: Bool {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app", !bundle.path.contains("/AppTranslocation/") else { return false }
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(Self.requirement as CFString, [], &requirement) == errSecSuccess
        else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// Starts or stops the daily check, following the Settings switch.
    func start() {
        loop?.cancel()
        guard Self.isAutomatic, canUpdate else { return }
        loop = Task {
            while !Task.isCancelled {
                await check()
                try? await Task.sleep(for: .seconds(86_400))
            }
        }
    }

    func check() async {
        switch state {
        case .checking, .downloading, .ready: return
        default: break
        }
        state = .checking
        do {
            let (data, _) = try await URLSession.shared.data(from: Self.latestURL)
            let release = try Release.decode(data)
            guard Self.isNewer(release.version, than: current) else {
                state = .upToDate
                return
            }
            state = .downloading(release.version)
            // URLSession's download gives no progress here, so the row is an indeterminate bar.
            let job = JobCenter.shared.begin("Downloading Folio \(release.version)")
            defer { JobCenter.shared.end(job) }
            staged = try await Self.download(release, near: Bundle.main.bundleURL)
            state = .ready(release.version)
            log.info("Folio \(release.version, privacy: .public) is ready to install")
        } catch {
            log.error("Update check failed: \(error.localizedDescription, privacy: .public)")
            state = .failed(error.localizedDescription)
        }
    }

    /// Folio › Check for Updates…, which reports the answer either way.
    func checkNow() {
        guard canUpdate else {
            NSWorkspace.shared.open(Self.releasesPage)
            return
        }
        Task {
            await check()
            switch state {
            case .ready: restart()
            case .upToDate: alert("Folio \(current) is the latest version.")
            case .failed(let reason): alert("Couldn't check for updates.", reason)
            default: break
            }
        }
    }

    /// Swaps the staged app into place. Called when Folio quits; the next launch is the new version.
    @discardableResult
    func installIfReady() -> Bool {
        guard let staged else { return false }
        do {
            _ = try FileManager.default.replaceItemAt(Bundle.main.bundleURL, withItemAt: staged)
            self.staged = nil
            return true
        } catch {
            log.error("Couldn't install the update: \(error.localizedDescription, privacy: .public)")
            state = .failed("Folio can't replace itself in its folder. Download the new version instead.")
            return false
        }
    }

    /// Installs now and opens the new version once this one has quit.
    func restart() {
        guard installIfReady() else {
            NSWorkspace.shared.open(Self.releasesPage)
            return
        }
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = [
            "-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; open "$2""#, "sh",
            String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath,
        ]
        try? relaunch.run()
        NSApp.terminate(nil)
    }

    private func alert(_ message: String, _ detail: String = "") {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.runModal()
    }
}

// MARK: - Download and checks (off the main actor)

extension Updater {
    nonisolated struct Release: Decodable, Sendable {
        struct Asset: Decodable, Sendable {
            let name: String
            let browserDownloadUrl: URL
        }
        let tagName: String
        let assets: [Asset]

        var version: String { tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName }
        func asset(_ name: String) -> URL? { assets.first { $0.name == name }?.browserDownloadUrl }

        static func decode(_ data: Data) throws -> Release {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(Release.self, from: data)
        }
    }

    nonisolated struct UpdateError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Numeric dotted versions: "0.10.0" is newer than "0.9.3".
    nonisolated static func isNewer(_ candidate: String, than installed: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let b = installed.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The hash `shasum -a 256` printed for `name`.
    nonisolated static func checksum(for name: String, in sums: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count == 2, parts[1] == name || parts[1] == "*" + name { return parts[0].lowercased() }
        }
        return nil
    }

    /// Downloads, checks and unpacks the release next to `bundle` (same volume, so the
    /// final swap is a rename). Returns the verified Folio.app.
    nonisolated static func download(_ release: Release, near bundle: URL) async throws -> URL {
        let zipName = "Folio-\(release.version).zip"
        guard let zip = release.asset(zipName), let sums = release.asset("SHA256SUMS.txt") else {
            throw UpdateError("The release has no \(zipName).")
        }
        let (sumData, _) = try await URLSession.shared.data(from: sums)
        guard let expected = checksum(for: zipName, in: String(decoding: sumData, as: UTF8.self)) else {
            throw UpdateError("SHA256SUMS.txt doesn't list \(zipName).")
        }
        let (file, response) = try await URLSession.shared.download(from: zip)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError("The download failed.") }
        let digest = SHA256.hash(data: try Data(contentsOf: file, options: .alwaysMapped))
        guard digest.map({ String(format: "%02x", $0) }).joined() == expected else {
            throw UpdateError("The download doesn't match its checksum.")
        }

        let folder = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundle, create: true)
        let app = folder.appending(path: "Folio.app")
        do {
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-x", "-k", file.path, folder.path]
            // Not waitUntilExit: that would park one of the few cooperative threads for the whole unzip.
            let status: Int32 = try await withCheckedThrowingContinuation { continuation in
                unzip.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do { try unzip.run() } catch { continuation.resume(throwing: error) }
            }
            guard status == 0 else { throw UpdateError("The download couldn't be unpacked.") }
            try verify(app, version: release.version)
        } catch {
            // Don't leave an unverified (or half-unpacked) app behind.
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return app
    }

    /// The app is intact, signed by Folio's team and is the version the release names.
    nonisolated static func verify(_ app: URL, version: String) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode))
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(Self.requirement as CFString, [], &requirement) == errSecSuccess,
            SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
        else { throw UpdateError("The new version isn't signed by Folio's developer.") }
        guard Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version else {
            throw UpdateError("The download isn't version \(version).")
        }
    }
}
