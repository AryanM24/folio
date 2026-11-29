import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import Testing

@testable import Folio

@Suite("Updater")
struct UpdaterTests {
    @Test func comparesVersionsNumerically() {
        #expect(Updater.isNewer("0.2.1", than: "0.2.0"))
        #expect(Updater.isNewer("0.10.0", than: "0.9.3"))
        #expect(Updater.isNewer("1.0", than: "0.99.99"))
        #expect(!Updater.isNewer("0.2.0", than: "0.2.0"))
        #expect(!Updater.isNewer("0.2", than: "0.2.0"))
        #expect(!Updater.isNewer("0.1.9", than: "0.2.0"))
    }

    @Test func readsTheChecksumForOneFile() {
        let sums = """
            b356bcbc8c79ccb9d03a5df4a57b86da5e7e0332c91d78f0500ae48436e32a70  Folio-0.2.0.dmg
            8C8994B3381FA8CF30B511C06779ADC11C2F9EE422852885DB69071DD2F70D70  Folio-0.2.0.zip
            """
        let zip = Updater.checksum(for: "Folio-0.2.0.zip", in: sums)
        #expect(zip == "8c8994b3381fa8cf30b511c06779adc11c2f9ee422852885db69071dd2f70d70")
        #expect(Updater.checksum(for: "Folio-0.2.zip", in: sums) == nil)
    }

    @Test func decodesAGitHubRelease() throws {
        let url = "https://github.com/AryanM24/folio/releases/download/v0.2.1/Folio-0.2.1.zip"
        let json = #"{"tag_name":"v0.2.1","assets":[{"name":"Folio-0.2.1.zip","browser_download_url":"\#(url)"}]}"#
        let release = try Updater.Release.decode(Data(json.utf8))
        #expect(release.version == "0.2.1")
        #expect(release.asset("Folio-0.2.1.zip")?.lastPathComponent == "Folio-0.2.1.zip")
        #expect(release.asset("SHA256SUMS.txt") == nil)
    }

    @Test func refusesAnUnsignedApp() throws {
        let app = FileManager.default.temporaryDirectory.appending(path: "folio-unsigned-\(UUID().uuidString)/Folio.app")
        try FileManager.default.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        #expect(throws: Updater.UpdateError.self) { try Updater.verify(app, version: "0.2.1") }
    }

    @MainActor @Test func aDevBuildNeverUpdatesItself() {
        #expect(!Updater.shared.canUpdate)
    }
}
