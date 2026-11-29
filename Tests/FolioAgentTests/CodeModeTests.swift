import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioConvert
import JavaScriptCore
import Testing

@testable import FolioAgent

@Suite("TypeScript stripping")
struct TypeStripperTests {
    /// Strips `source` and evaluates it, returning the value of the last expression as JSON.
    private func run(_ source: String) -> String? {
        let js = JSContext()!
        var error: String?
        js.exceptionHandler = { _, e in error = e?.toString() }
        let value = js.evaluateScript(TypeStripper.strip(source))
        #expect(error == nil, "\(error ?? "") in:\n\(TypeStripper.strip(source))")
        return js.objectForKeyedSubscript("JSON").invokeMethod("stringify", withArguments: [value as Any]).toString()
    }

    @Test(
        "TypeScript agents write runs as JavaScript",
        arguments: [
            ("const n: number = 2; n * 3", "6"),
            ("let s: string | null = 'a'; s", "\"a\""),
            ("function add(a: number, b: number = 1): number { return a + b }; add(2)", "3"),
            ("const f = (x: number, y?: string): string => `${x}${y ?? ''}`; f(4)", "\"4\""),
            ("interface Row { name: string; total?: number }\nconst r: Row = { name: 'x', total: 2 }; r.total", "2"),
            ("type Pair<T> = [T, T];\nconst p: Pair<number> = [1, 2]; p[1]", "2"),
            ("const v = ({ a: 1 } as any).a as number; v", "1"),
            ("const m = new Map<string, number>(); m.set('k', 5); m.get('k')!", "5"),
            ("const xs: Array<{ n: number }> = [{ n: 1 }, { n: 2 }]; xs.map((x): number => x.n * 2)", "[2,4]"),
            ("const t = true ? 'yes' : 'no'; t", "\"yes\""),
            ("function id<T>(x: T): T { return x }; id<string>('z')", "\"z\""),
            ("const o = { a: 1, b: { c: 'd' } }; o.b.c", "\"d\""),
            ("const { a, b }: { a: number; b: number } = { a: 1, b: 2 }; a + b", "3"),
            ("const re = /a:b/g; 'xa:by'.replace(re, '-')", "\"x-y\""),
            ("const total = [1, 2, 3].reduce((t: number, n: number) => t + n, 0); total", "6"),
            ("export type Kind = 'a' | 'b';\nconst k: Kind = 'b'; k", "\"b\""),
            ("const label = (n: number) => n > 1 ? `${n} files` : 'one file'; label(3)", "\"3 files\""),
            ("const x = { y: 2 }; x!.y", "2"),
            ("const c = [1, 2] as const; c.length", "2"),
        ])
    func runs(_ source: String, _ expected: String) {
        #expect(run(source) == expected)
    }

    @Test func leavesStringsAndCommentsAlone() {
        let source = "const s = 'a: string'; // b: number\n/* c as d */ s"
        #expect(TypeStripper.strip(source) == source)
    }
}

private func makeContext(_ root: URL) -> ToolContext { ToolContext(policy: PathPolicy(roots: [root], cwd: root)) }

@Suite("folio_batch and folio_script")
struct CodeModeTests {
    @Test func batchRunsCallsInOrderAndReportsFailures() async throws {
        let root = try makeTempFolder()
        for i in 0..<6 { try Data("file \(i)".utf8).write(to: root.appending(path: "f\(i).txt")) }
        var calls: [JSONValue] = (0..<6).map {
            ["tool": "folio_inspect", "arguments": ["paths": [.string(root.appending(path: "f\($0).txt").path)]]]
        }
        calls.insert(["tool": "find", "arguments": ["paths": [.string(root.path)]]], at: 0)
        calls.append(["tool": "folio_nope"])
        calls.append(["tool": "folio_inspect", "arguments": ["paths": ["/etc/passwd"]]])
        let output = try await MCPTools.batch.call(Arguments(["calls": .array(calls), "concurrency": 3]), makeContext(root))
        let results = try #require(output.structured["results"]?.array)
        #expect(results.count == 9)
        #expect(results[0]["tool"] == "folio_find")
        #expect(results[0]["result"]?["count"] == 6)
        #expect(results[3]["result"]?["files"]?.array?.first?["path"]?.string?.hasSuffix("f2.txt") == true)
        #expect(results[7]["ok"] == false && results[7]["error"]?["code"] == "unknown_tool")
        #expect(results[8]["ok"]?.bool == false || results[8]["result"]?["files"]?.array?.first?["error"] != nil)
        #expect(output.structured["ok"]?.int ?? 0 >= 7)
    }

    @Test func batchStopsOnErrorWhenAsked() async throws {
        let root = try makeTempFolder()
        let calls: [JSONValue] = [["tool": "folio_nope"]] + Array(repeating: ["tool": "folio_formats"], count: 5)
        let output = try await MCPTools.batch.call(
            Arguments(["calls": .array(calls), "concurrency": 1, "stop_on_error": true]), makeContext(root))
        #expect(output.structured["skipped"] == 5)
    }

    @Test func batchValidatesArguments() async throws {
        let root = try makeTempFolder()
        await #expect(throws: ArgumentError.self) {
            _ = try await MCPTools.batch.call(Arguments(["calls": []]), makeContext(root))
        }
        await #expect(throws: ArgumentError.self) {
            _ = try await MCPTools.batch.call(Arguments(["calls": [["tool": "folio_find", "arguments": "x"]]]), makeContext(root))
        }
    }

    @Test func scriptLoopsOverToolsAndReturnsOnlyTheSummary() async throws {
        let root = try makeTempFolder()
        for (name, size) in [("a.txt", 10), ("b.txt", 300), ("c.md", 50)] {
            try Data(repeating: 65, count: size).write(to: root.appending(path: name))
        }
        let code = """
            interface Hit { path: string; bytes: number }
            const found = folio.find({ paths: [\(JSONValue.string(root.path).encoded)] });
            const big: Hit[] = found.files.filter((f: Hit) => f.bytes > 20);
            console.log('checked', found.files.length);
            const formats = folio.call('formats', {});
            return { big: big.map(f => f.path.split('/').pop()).sort(), hasFormats: formats != null };
            """
        let output = try await MCPTools.script.call(Arguments(["code": .string(code)]), makeContext(root))
        #expect(output.isError == false, "\(output.structured.encoded)")
        #expect(output.structured["result"]?["big"] == ["b.txt", "c.md"])
        #expect(output.structured["result"]?["hasFormats"] == true)
        #expect(output.structured["logs"] == ["checked 3"])
        #expect(output.structured["calls"] == 2)
    }

    @Test func scriptBatchesInParallelAndCatchesToolErrors() async throws {
        let root = try makeTempFolder()
        try Data("x".utf8).write(to: root.appending(path: "a.txt"))
        let code = """
            const rows = folio.batch([['inspect', { paths: [\(JSONValue.string(root.appending(path: "a.txt").path).encoded)] }], { tool: 'nope' }]);
            let caught = '';
            try { folio.call('folio_nope', {}) } catch (e) { caught = (e as any).folio.code }
            return { oks: rows.map(r => r.ok), caught };
            """
        let output = try await MCPTools.script.call(Arguments(["code": .string(code)]), makeContext(root))
        #expect(output.structured["result"]?["oks"] == [true, false], "\(output.structured.encoded)")
        #expect(output.structured["result"]?["caught"] == "unknown_tool")
    }

    @Test func scriptErrorsAreReported() async throws {
        let root = try makeTempFolder()
        let thrown = try await MCPTools.script.call(Arguments(["code": "throw new Error('nope')"]), makeContext(root))
        #expect(thrown.isError && thrown.structured["error"]?["message"]?.string?.contains("nope") == true)
        let syntax = try await MCPTools.script.call(Arguments(["code": "enum E { A }"]), makeContext(root))
        #expect(syntax.isError)
        let huge = try await MCPTools.script.call(Arguments(["code": "return 'x'.repeat(400000)"]), makeContext(root))
        #expect(huge.isError && huge.structured["error"]?["message"]?.string?.contains("256 KB") == true)
    }

    @Test func scriptHasNoWayOutButFolio() async throws {
        let root = try makeTempFolder()
        let code = "return [typeof require, typeof fetch, typeof setTimeout, typeof process, typeof XMLHttpRequest]"
        let output = try await MCPTools.script.call(Arguments(["code": .string(code)]), makeContext(root))
        #expect(output.structured["result"] == ["undefined", "undefined", "undefined", "undefined", "undefined"])
        let outside = try await MCPTools.script.call(
            Arguments(["code": "return folio.batch([['find', { paths: ['/etc'] }]])[0].ok"]), makeContext(root))
        #expect(outside.structured["result"] == false)
    }

    @Test func runawayScriptsStopAtTheTimeout() async throws {
        let root = try makeTempFolder()
        let start = ContinuousClock.now
        let output = try await MCPTools.script.call(
            Arguments(["code": "while (true) { folio.formats({}) }", "timeout_s": 1]), makeContext(root))
        #expect(output.isError)
        #expect(ContinuousClock.now - start < .seconds(20))
    }

    @Test func apiDeclarationsCoverEveryTool() {
        let api = CodeMode.typeScriptAPI()
        for tool in MCPTools.callable { #expect(api.contains(CodeMode.helperName(tool.name) + "(args:")) }
        #expect(CodeMode.helperName("folio_make_pdf") == "makePdf")
        #expect(CodeMode.helperName("folio_video_render") == "videoRender")
        #expect(!api.contains("folio_batch"))
    }
}
