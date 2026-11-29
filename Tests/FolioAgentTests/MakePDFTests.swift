import AppKit
import FolioConvert
import PDFKit
import Testing

@testable import FolioAgent

@Suite("folio_make_pdf", .timeLimit(.minutes(1)))
struct MakePDFTests {
    func request(_ id: Int, _ method: String, _ params: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": .int(Int64(id)), "method": .string(method), "params": params]
    }

    @Test func inlineMarkdownOverMCP() async throws {
        let folder = try makeTempFolder()
        let (server, outbox) = makeServer(roots: [folder])
        let arguments: JSONValue = [
            "markdown": "# Hello\n\nA paragraph.\n\n| A | B |\n|---|--:|\n| x | 1 |\n",
            "output": .string(folder.appending(path: "hello.pdf").path), "theme": "memo",
        ]
        await server.receive(request(1, "tools/call", ["name": "folio_make_pdf", "arguments": arguments]))
        let result = try #require(await outbox.response(1)?["result"])
        #expect(result["isError"] != true)
        let output = try #require(result["structuredContent"]?["output"]?.string)
        #expect(output.hasSuffix("hello.pdf"))
        #expect(result["structuredContent"]?["pages"] == 1)
        #expect(PDFDocument(url: URL(filePath: output))?.string?.contains("A paragraph.") == true)

        // Never overwrites: the same call again gets a free name.
        await server.receive(request(2, "tools/call", ["name": "folio_make_pdf", "arguments": arguments]))
        #expect(await outbox.response(2)?["result"]?["structuredContent"]?["output"]?.string?.hasSuffix("hello 2.pdf") == true)
    }

    @Test func fileInputWritesNextToIt() async throws {
        let folder = try makeTempFolder()
        let input = folder.appending(path: "notes.md")
        try Data("# Notes\n\nSome text.\n".utf8).write(to: input)
        var request = Agent.MakePDFOptions()
        request.path = input.path
        let result = await Agent.makePDF(request, context: ToolContext(policy: PathPolicy(roots: [folder])))
        #expect(!result.isError)
        #expect(result.structured["output"]?.string == folder.appending(path: "notes.pdf").path)
        #expect(result.structured["title"] == "Notes")
    }

    @Test func refusals() async throws {
        let folder = try makeTempFolder()
        let context = ToolContext(policy: PathPolicy(roots: [folder]))
        var request = Agent.MakePDFOptions()
        request.markdown = "# Hi"
        #expect(await Agent.makePDF(request, context: context).isError)  // no output given
        request.output = "/etc/out.pdf"
        #expect(await Agent.makePDF(request, context: context).structured["error"]?["code"] == "PATH_NOT_ALLOWED")
        request.path = folder.appending(path: "x.md").path
        #expect(await Agent.makePDF(request, context: context).isError)  // both markdown and path
    }

    @Test func cliReadsStdinFlagsAndRefusesBadThemes() async {
        #expect(await CLI.main(["pdf"]) == 2)
        #expect(await CLI.main(["pdf", "a.md", "--theme", "neon"]) == 2)
        #expect(await CLI.main(["pdf", "--help"]) == 0)
    }
}
