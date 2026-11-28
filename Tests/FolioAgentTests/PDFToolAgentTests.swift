import AppKit
import FolioConvert
import PDFKit
import Testing

@testable import FolioAgent

/// The PDF product tools through `Agent.run`, as the CLI and MCP server call them.
@Suite("PDF tools for agents", .timeLimit(.minutes(2)))
struct PDFToolAgentTests {
    /// A one-page PDF reading `lines`, one per line.
    static func pdf(_ lines: [String], in folder: URL, name: String) throws -> URL {
        let url = folder.appending(path: "\(name).pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        for (index, line) in lines.enumerated() {
            let ct = CTLineCreateWithAttributedString(
                NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black]))
            context.textPosition = CGPoint(x: 72, y: 700 - CGFloat(index) * 30)
            CTLineDraw(ct, context)
        }
        context.endPDFPage()
        context.closePDF()
        return url
    }

    func context(_ folder: URL) -> ToolContext { ToolContext(policy: PathPolicy(roots: [folder])) }

    func output(_ result: ToolOutput) -> String? { result.structured["results"]?.array?.first?["output"]?.string }

    @Test func passwordIsNeverAnOption() async throws {
        let folder = try makeTempFolder()
        let input = try Self.pdf(["Hello"], in: folder, name: "a")
        let result = await Agent.run(
            tool: "pdf.protect", paths: [input.path], options: ["password": "hunter2"], environment: [:], context: context(folder))
        #expect(result.isError)
        #expect(!result.text.contains("hunter2"))
        #expect(result.text.contains("FOLIO_PASSWORD"))
        let tool = try #require(AgentCatalog.tool(id: "pdf.protect"))
        let schema = AgentCatalog.optionsSchema(tool)
        #expect(schema["properties"]?["password"] == nil)
    }

    @Test func protectThenUnlockWithEnvironmentPassword() async throws {
        let folder = try makeTempFolder()
        let input = try Self.pdf(["Quarterly numbers"], in: folder, name: "report")
        let env = ["FOLIO_PASSWORD": "s3cret pass"]
        let protected = await Agent.run(
            tool: "pdf.protect", paths: [input.path], options: ["permissions": "print"], environment: env, context: context(folder))
        let protectedPath = try #require(output(protected))
        #expect(!protected.text.contains("s3cret"))
        let reopened = try #require(PDFDocument(url: URL(fileURLWithPath: protectedPath)))
        #expect(reopened.isLocked)
        #expect(!reopened.unlock(withPassword: "wrong"))
        #expect(reopened.unlock(withPassword: "s3cret pass"))
        #expect(reopened.allowsPrinting && !reopened.allowsCopying)

        // The open password can't lift the restrictions (the owner password is random)...
        let refused = await Agent.run(tool: "pdf.unlock", paths: [protectedPath], environment: env, context: context(folder))
        #expect(refused.isError)

        // ...but a plain password-protected file unlocks.
        let plainProtect = await Agent.run(tool: "pdf.protect", paths: [input.path], environment: env, context: context(folder))
        let plainPath = try #require(output(plainProtect))
        let unlocked = await Agent.run(tool: "pdf.unlock", paths: [plainPath], environment: env, context: context(folder))
        let unlockedPath = try #require(output(unlocked))
        let plain = try #require(PDFDocument(url: URL(fileURLWithPath: unlockedPath)))
        #expect(!plain.isEncrypted)
        #expect(plain.page(at: 0)?.string?.contains("Quarterly numbers") == true)

        let missing = await Agent.run(tool: "pdf.unlock", paths: [protectedPath], environment: [:], context: context(folder))
        #expect(missing.isError)
    }
}
