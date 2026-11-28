import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioConvert
import Testing

@testable import FolioAgent

/// The on-device AI tools through `Agent.run`, as `folio_run` calls them.
@Suite("AI tools for agents", .timeLimit(.minutes(2)))
struct IntelligenceAgentTests {
    @Test func catalogHasTheToolsButNoChatTool() {
        for id in ["docs.translate", "sheets.fromScan", "media.upscale"] { #expect(AgentCatalog.tool(id: id) != nil, "missing \(id)") }
        #expect(!AgentCatalog.all.contains { $0.id.contains("summar") || $0.id.contains("ask") })
        #expect(!MCPTools.all.contains { $0.name.contains("summar") || $0.name.contains("chat") })
    }

    /// A missing language is a stable error code with a hint, never a prompt; or, where the
    /// languages are installed, a translated file.
    @Test func translateFailsCleanlyOrTranslates() async throws {
        let folder = try makeTempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "note.txt")
        try Data("The meeting moves to Thursday afternoon because the room is booked on Wednesday.".utf8).write(to: input)
        let result = await Agent.run(
            tool: "docs.translate", paths: [input.path], options: ["to": "fr"], context: ToolContext(policy: PathPolicy(roots: [folder])))
        let first = try #require(result.structured["results"]?.array?.first)
        if let code = first["error"]?["code"]?.string {
            #expect(["LANGUAGE_NOT_INSTALLED", "UNAVAILABLE"].contains(code))
            #expect(first["error"]?["hint"]?.string?.isEmpty == false)
        } else {
            #expect(first["output"]?.string?.hasSuffix("note (French).txt") == true)
        }
        let bad = await Agent.run(
            tool: "docs.translate", paths: [input.path], options: ["to": "xx"], context: ToolContext(policy: PathPolicy(roots: [folder])))
        #expect(bad.isError)
    }
}
