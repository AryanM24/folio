import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioAgent
import Testing

@testable import Folio

@Suite("folio:// links")
struct FolioLinkTests {
    private func parse(_ text: String, exists: @escaping (String) -> Bool = { _ in true }) -> FolioLink.Route? {
        FolioLink.parse(URL(string: text)!, exists: exists)
    }

    @Test func convertTakesPathsAndFormat() {
        let route = parse("folio://convert?path=/tmp/a.png&path=/tmp/b.png&to=JPEG")
        #expect(route == .convert([URL(filePath: "/tmp/a.png"), URL(filePath: "/tmp/b.png")], format: "jpeg"))
    }

    @Test func decodesPercentEscapesAndFileURLs() {
        #expect(parse("folio://open?path=/tmp/My%20File.md") == .open(URL(filePath: "/tmp/My File.md")))
        #expect(parse("folio://open?path=file%3A%2F%2F%2Ftmp%2Fa.md") == .open(URL(filePath: "/tmp/a.md")))
    }

    @Test func expandsTilde() {
        guard case .open(let url) = parse("folio://open?path=~/a.md") else {
            Issue.record("not parsed")
            return
        }
        #expect(url.path == NSHomeDirectory() + "/a.md")
    }

    @Test func refusesRelativeAndOtherUserPaths() {
        #expect(parse("folio://open?path=a.md") == nil)
        #expect(parse("folio://open?path=../a.md") == nil)
        #expect(parse("folio://open?path=~root/a.md") == nil)
        #expect(parse("folio://open?path=https%3A%2F%2Fexample.com%2Fa.md") == nil)
    }

    @Test func refusesNetworkAutomountPaths() {
        for path in [
            "/net/server/share/a.pdf", "/Network/Servers/x/a.pdf", "/automount/a.pdf", "/net", "/NET/s/a.pdf",
            "/private/var/automount/a.pdf", "/System/Volumes/Data/Network/x",
        ] {
            #expect(FolioLink.resolve(path) == nil)
        }
        #expect(FolioLink.resolve("/Users/you/a.pdf") != nil)
        #expect(FolioLink.existsLocally("/") == true)
        #expect(FolioLink.existsLocally("/no/such/file") == false)
    }

    @Test func ignoresMissingFiles() {
        let route = parse("folio://convert?path=/tmp/a.png&path=/tmp/gone.png") { $0 == "/tmp/a.png" }
        #expect(route == .convert([URL(filePath: "/tmp/a.png")], format: nil))
        #expect(parse("folio://convert?path=/tmp/gone.png") { _ in false } == nil)
    }

    @Test func capsPathsAtOneHundred() {
        let query = (0..<150).map { "path=/tmp/\($0).png" }.joined(separator: "&")
        guard case .convert(let urls, _) = parse("folio://convert?" + query) else {
            Issue.record("not parsed")
            return
        }
        #expect(urls.count == FolioLink.maxPaths)
    }

    @Test func toolAndSearch() {
        #expect(parse("folio://tool?id=pdf.merge&path=/tmp/a.pdf") == .tool(id: "pdf.merge", [URL(filePath: "/tmp/a.pdf")]))
        #expect(parse("folio://tool?path=/tmp/a.pdf") == nil)
        #expect(parse("folio://search?q=tax%20invoice") == .search("tax invoice"))
        #expect(parse("folio://search?q=%20") == nil)
    }

    @Test func ignoresUnknownRoutesAndSchemes() {
        #expect(parse("folio://delete?path=/tmp/a.png") == nil)
        #expect(parse("folio://?path=/tmp/a.png") == nil)
        #expect(parse("https://convert?path=/tmp/a.png") == nil)
    }
}

@Suite("Jobs")
struct JobCenterTests {
    @Test func overallIsTheMeanOfKnownFractions() {
        #expect(JobCenter.overall([]) == nil)
        #expect(JobCenter.overall([nil, nil]) == nil)
        #expect(JobCenter.overall([0.5, nil, 1]) == 0.75)
    }

    @Test func agentJobsUseTheirOwnIds() {
        let center = JobCenter()
        let id = center.begin("Converting a.png")
        center.apply(AgentJobEvent(id: id, title: "Hello", fraction: 0.5, state: .running))
        #expect(center.jobs.count == 2)
        center.apply(AgentJobEvent(id: id, title: "Hello", fraction: nil, state: .done))
        #expect(center.jobs.map(\.id) == [id])
    }
}
