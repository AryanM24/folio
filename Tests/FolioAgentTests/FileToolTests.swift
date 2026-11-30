import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioConvert
import FolioDocs
import PDFKit
import Testing

@testable import FolioAgent

private func call(_ tool: MCPTool, _ arguments: JSONValue, root: URL) async throws -> ToolOutput {
    try await tool.call(Arguments(arguments.object ?? [:]), ToolContext(policy: PathPolicy(roots: [root], cwd: root)))
}

@Suite("folio_sheet")
struct SheetToolTests {
    @Test func createsAWorkbookAndReturnsComputedFormulas() async throws {
        let root = try makeTempFolder()
        let path = root.appending(path: "budget.xlsx").path
        let made = try await call(
            MCPTools.sheet,
            [
                "path": .string(path),
                "set": ["A1": "item", "B1": "qty", "A2": "pen", "B2": 3, "A3": "pad", "B3": 2.5, "B4": "=SUM(B2:B3)", "C1": "=1/0"],
            ], root: root)
        #expect(!made.isError)
        #expect(made.structured["output"]?.string == path)
        #expect(made.structured["written"]?["B4"]?.double == 5.5)
        #expect(made.structured["formula_errors"]?.array?.first?["cell"] == "Sheet1!C1")
        #expect(made.structured["duration_ms"]?.int != nil)

        let read = try await call(MCPTools.sheet, ["path": .string(path), "range": "A1:B4", "header": true, "formulas": true], root: root)
        #expect(read.structured["columns"] == ["item", "qty"])
        let records = try #require(read.structured["records"]?.array)
        #expect(records.count == 3)
        #expect(records[0]["qty"] == 3)  // a number, not "3"
        #expect(records[2]["qty"]?.double == 5.5)
        #expect(read.structured["formulas"]?["B4"] == "=SUM(B2:B3)")
    }

    @Test func editsWriteACopyAndNeverOverwrite() async throws {
        let root = try makeTempFolder()
        let csv = root.appending(path: "data.csv")
        try Data("name,score\nada,90\n".utf8).write(to: csv)
        let edited = try await call(
            MCPTools.sheet, ["path": .string(csv.path), "set": ["B2": 95], "append": [["bob", 70]]], root: root)
        let output = try #require(edited.structured["output"]?.string)
        #expect(output.hasSuffix("data edited.csv"))
        #expect(try String(contentsOf: csv, encoding: .utf8) == "name,score\nada,90\n")  // input untouched
        #expect(try String(contentsOfFile: output, encoding: .utf8).contains("bob,70"))

        let again = try await call(MCPTools.sheet, ["path": .string(csv.path), "set": ["A1": "x"], "output": .string(output)], root: root)
        #expect(again.isError)
        #expect(again.structured["error"]?["code"] == "OUTPUT_EXISTS")
    }

    @Test func rangesSheetsAndTruncation() async throws {
        let root = try makeTempFolder()
        let path = root.appending(path: "multi.xlsx").path
        _ = try await call(
            MCPTools.sheet,
            ["path": .string(path), "set": ["A1": [[1, 2, 3], [4, 5, 6], [7, 8, 9]], "Other!A1": "hello"]], root: root)
        let columns = try await call(MCPTools.sheet, ["path": .string(path), "range": "B:C"], root: root)
        #expect(columns.structured["values"] == [[2, 3], [5, 6], [8, 9]])
        let rows = try await call(MCPTools.sheet, ["path": .string(path), "range": "2:3"], root: root)
        #expect(rows.structured["values"] == [[4, 5, 6], [7, 8, 9]])
        let other = try await call(MCPTools.sheet, ["path": .string(path), "sheet": "other"], root: root)
        #expect(other.structured["values"] == [["hello"]])
        #expect(other.structured["sheets"]?.array?.count == 2)
        let cut = try await call(MCPTools.sheet, ["path": .string(path), "max_cells": 3], root: root)
        #expect(cut.structured["truncated"] == true)
        #expect(cut.structured["values"] == [[1, 2, 3]])
        #expect(cut.structured["next_range"] == "A2:C3")
        let missing = try await call(MCPTools.sheet, ["path": .string(path), "sheet": "Nope"], root: root)
        #expect(missing.isError)
    }

    @Test func argumentsAreValidated() {
        #expect(throws: ArgumentError.self) { try SheetEdits(set: ["B": 1], append: nil) }
        #expect(throws: ArgumentError.self) { try SheetEdits(set: ["A1": ["x": 1]], append: nil) }
        #expect(throws: ArgumentError.self) { try SheetEdits(set: nil, append: [1, 2]) }
        #expect(SheetEdits.split("'My sheet'!B3") == ("My sheet", "B3"))
        #expect(SheetReader.iso(45000) == "2023-03-15")
        #expect(SheetReader.iso(45000.5) == "2023-03-15T12:00:00")
    }
}

@Suite("folio_find")
struct FindToolTests {
    @Test func filtersAndDuplicates() async throws {
        let root = try makeTempFolder()
        let sub = root.appending(path: "sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("same bytes".utf8).write(to: root.appending(path: "a.txt"))
        try Data("same bytes".utf8).write(to: sub.appending(path: "copy.txt"))
        try Data("other bytes".utf8).write(to: root.appending(path: "b.txt"))
        try Data(repeating: 1, count: 2000).write(to: root.appending(path: "IMG_1.png"))
        try Data("hidden".utf8).write(to: root.appending(path: ".secret.txt"))

        let all = try await call(MCPTools.find, ["paths": [.string(root.path)]], root: root)
        #expect(all.structured["count"] == 4)  // hidden skipped
        let images = try await call(MCPTools.find, ["paths": [.string(root.path)], "kinds": ["image"]], root: root)
        #expect(images.structured["files"]?.array?.first?["path"]?.string?.hasSuffix("IMG_1.png") == true)
        let named = try await call(MCPTools.find, ["paths": [.string(root.path)], "name": "img_*.PNG", "min_bytes": 1000], root: root)
        #expect(named.structured["count"] == 1)
        let flat = try await call(MCPTools.find, ["paths": [.string(root.path)], "recursive": false, "extensions": [".TXT"]], root: root)
        #expect(flat.structured["count"] == 2)

        let dupes = try await call(MCPTools.find, ["paths": [.string(root.path)], "duplicates": true], root: root)
        let groups = try #require(dupes.structured["duplicates"]?.array)
        #expect(groups.count == 1)
        #expect(groups[0]["paths"]?.array?.count == 2)
        #expect(dupes.structured["wasted_bytes"] == 10)

        let sorted = try await call(
            MCPTools.find, ["paths": [.string(root.path)], "sort": "size", "descending": true, "limit": 1], root: root)
        #expect(sorted.structured["files"]?.array?.first?["bytes"] == 2000)
        #expect(sorted.structured["truncated"] == true)
    }

    @Test func walkSkipsFoldersThePolicyDenies() async throws {
        let root = try makeTempFolder()
        // With home = root, `Library` and `.ssh` below it are denied even though root is allowed.
        for dir in ["Library", ".ssh", "ok"] {
            try FileManager.default.createDirectory(at: root.appending(path: dir), withIntermediateDirectories: true)
            try Data(dir.utf8).write(to: root.appending(path: "\(dir)/file.txt"))
        }
        let context = ToolContext(policy: PathPolicy(roots: [root], home: root, cwd: root))
        let result = try await MCPTools.find.call(Arguments(["paths": [.string(root.path)], "include_hidden": true]), context)
        let paths = result.structured["files"]?.array?.compactMap { $0["path"]?.string } ?? []
        #expect(paths.count == 1)
        #expect(paths.first?.hasSuffix("/ok/file.txt") == true)
    }

    @Test func refusesFoldersOutsideTheRoots() async throws {
        let root = try makeTempFolder()
        let result = try await call(MCPTools.find, ["paths": ["/etc"]], root: root)
        #expect(result.isError)
        #expect(result.structured["errors"]?.array?.first?["error"]?["code"] == "PATH_NOT_ALLOWED")
        #expect(throws: ArgumentError.self) { try FindQuery.date("yesterday", "modified_after") }
    }
}

@Suite("folio_pdf_form")
struct PDFFormToolTests {
    /// A one-page PDF with a text field, a checkbox, a two-button radio group and a choice list.
    func makeForm(in root: URL) throws -> URL {
        let document = PDFDocument()
        let page = PDFPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 612, height: 792), for: .mediaBox)
        func widget(_ name: String, _ y: CGFloat, _ configure: (PDFAnnotation) -> Void) {
            let w = PDFAnnotation(bounds: CGRect(x: 72, y: y, width: 200, height: 24), forType: .widget, withProperties: nil)
            configure(w)
            w.fieldName = name  // after the type: setting the type resets the name
            page.addAnnotation(w)
        }
        widget("Name", 700) { $0.widgetFieldType = .text }
        widget("Agree", 650) {
            $0.widgetFieldType = .button
            $0.widgetControlType = .checkBoxControl
        }
        for (i, option) in ["Basic", "Pro"].enumerated() {
            widget("Plan", 600 - CGFloat(i) * 30) {
                $0.widgetFieldType = .button
                $0.widgetControlType = .radioButtonControl
                $0.buttonWidgetStateString = option
            }
        }
        widget("Color", 500) {
            $0.widgetFieldType = .choice
            $0.choices = ["Red", "Green"]
        }
        document.insert(page, at: 0)
        let url = root.appending(path: "form.pdf")
        #expect(document.write(to: url))
        return url
    }

    @Test func listsFillsAndReportsProblems() async throws {
        let root = try makeTempFolder()
        let url = try makeForm(in: root)
        let listed = try await call(MCPTools.pdfForm, ["path": .string(url.path)], root: root)
        let fields = try #require(listed.structured["fields"]?.array)
        #expect(fields.compactMap { $0["name"]?.string } == ["Name", "Agree", "Plan", "Color"])
        #expect(fields.compactMap { $0["type"]?.string } == ["text", "checkbox", "radio", "choice"])
        #expect(fields[2]["choices"] == ["Basic", "Pro"])

        let filled = try await call(
            MCPTools.pdfForm,
            ["path": .string(url.path), "values": ["Name": "Ada Lovelace", "Agree": true, "Plan": "Pro", "Color": "Blue", "Nope": "x"]],
            root: root)
        #expect(filled.structured["filled"] == ["Agree", "Name", "Plan"])
        #expect(filled.structured["problems"]?.array?.count == 2)
        let output = try #require(filled.structured["output"]?.string)
        #expect(output.hasSuffix("form filled.pdf"))

        // The values survive a save and reopen.
        let reread = try await call(MCPTools.pdfForm, ["path": .string(output)], root: root)
        let values = try #require(reread.structured["fields"]?.array).map { $0["value"] }
        #expect(values == ["Ada Lovelace", true, "Pro", .null])
        // The input is unchanged.
        let original = try await call(MCPTools.pdfForm, ["path": .string(url.path)], root: root)
        #expect(original.structured["fields"]?.array?.first?["value"] != "Ada Lovelace")
    }

    @Test func flattenRemovesTheFields() async throws {
        let root = try makeTempFolder()
        let url = try makeForm(in: root)
        let flat = try await call(
            MCPTools.pdfForm, ["path": .string(url.path), "values": ["Name": "Grace"], "flatten": true, "output": "flat.pdf"], root: root)
        #expect(flat.structured["flattened"] == true)
        let document = try #require(PDFDocument(url: root.appending(path: "flat.pdf")))
        #expect(document.page(at: 0)?.annotations.contains { $0.type == "Widget" } == false)
        #expect(document.string?.contains("Grace") == true)
    }
}

@Suite("folio_docx_fill")
struct DocxFillToolTests {
    let word = RunReplacer(replacements: ["{{name}}": "Ada & Co", "old": "new"], ignoreCase: false, word: true)

    @Test func matchesAcrossRunsAndKeepsTheFirstRunsFormatting() {
        let xml =
            #"<w:body><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>Dear {{na</w:t></w:r><w:r><w:t>me}}, hi</w:t></w:r></w:p></w:body>"#
        let (out, counts) = word.apply(xml)
        #expect(counts["{{name}}"] == 1)
        #expect(out.contains(#"<w:t xml:space="preserve">Dear Ada &amp; Co</w:t>"#))
        #expect(out.contains(#"<w:t xml:space="preserve">, hi</w:t>"#))
        #expect(out.contains("<w:rPr><w:b/></w:rPr>"))
    }

    @Test func neverCrossesParagraphsOrTouchesDeletedText() {
        let xml =
            #"<w:p><w:r><w:t>ol</w:t></w:r></w:p><w:p><w:r><w:t>d</w:t></w:r><w:del><w:r><w:delText>old</w:delText></w:r></w:del><w:r><w:tab/><w:t xml:space="preserve"> old &amp; old</w:t></w:r></w:p>"#
        let (out, counts) = word.apply(xml)
        #expect(counts["old"] == 2)
        #expect(out.contains("<w:delText>old</w:delText>"))
        #expect(out.contains(#"<w:t xml:space="preserve"> new &amp; new</w:t>"#))
        #expect(out.hasPrefix("<w:p><w:r><w:t>ol</w:t>"))
    }

    @Test func powerPointAndEntities() {
        let slides = RunReplacer(replacements: ["Q1": "Q2"], ignoreCase: true, word: false)
        let (out, counts) = slides.apply(#"<a:p><a:r><a:t>q</a:t></a:r><a:r><a:t>1 results</a:t></a:r></a:p>"#)
        #expect(counts["Q1"] == 1)
        #expect(out.contains(">Q2</a:t>"))
        #expect(RunReplacer.unescape("a &lt;b&gt; &#x41;&#66; &bogus; &") == "a <b> AB &bogus; &")
        #expect(RunReplacer.isTextPart("word/header2.xml", word: true))
        #expect(!RunReplacer.isTextPart("word/styles.xml", word: true))
        #expect(RunReplacer.isTextPart("ppt/slides/slide3.xml", word: false))
    }

    @Test func writesANewDocxAndCounts() async throws {
        let root = try makeTempFolder()
        let document =
            #"<?xml version="1.0"?><w:document><w:body><w:p><w:r><w:t>Hello {{name}}</w:t></w:r></w:p></w:body></w:document>"#
        let zip = ZipArchive.archive([
            .init(path: "[Content_Types].xml", data: Data("<Types/>".utf8)), .init(path: "word/document.xml", data: Data(document.utf8)),
        ])
        let url = root.appending(path: "letter.docx")
        try zip.write(to: url)
        let dry = try await call(
            MCPTools.docxFill, ["path": .string(url.path), "replacements": ["{{name}}": "Ada"], "dry_run": true], root: root)
        #expect(dry.structured["total"] == 1)
        #expect(dry.structured["output"] == nil)
        let result = try await call(
            MCPTools.docxFill, ["path": .string(url.path), "replacements": ["{{name}}": "Ada", "missing": "x"]], root: root)
        #expect(result.structured["unmatched"] == ["missing"])
        let output = try #require(result.structured["output"]?.string)
        let xml = try #require(ZipArchive.read("word/document.xml", from: try Data(contentsOf: URL(fileURLWithPath: output))))
        #expect(String(decoding: xml, as: UTF8.self).contains("Hello Ada"))
        #expect(ZipArchive.read("[Content_Types].xml", from: try Data(contentsOf: URL(fileURLWithPath: output))) == Data("<Types/>".utf8))

        await #expect(throws: ArgumentError.self) {
            try await call(MCPTools.docxFill, ["path": .string(url.path), "replacements": [:]], root: root)
        }
    }
}

@Suite("folio_diff")
struct DiffToolTests {
    @Test func hunksHaveLineNumbersAndContext() throws {
        let a = (1...20).map { "line \($0)" }.joined(separator: "\n")
        let b = a.replacing("line 5\n", with: "line five\n").replacing("line 18", with: "line 18\nadded")
        let result = try TextDiff(context: 2).compare(a, b)
        #expect(result.added == 2)
        #expect(result.removed == 1)
        #expect(result.hunks.count == 2)
        #expect(result.hunks[0].aStart == 3)
        #expect(result.hunks[0].lines == [" line 3", " line 4", "-line 5", "+line five", " line 6", " line 7"])
        #expect(result.unified.hasPrefix("@@ -3,5 +3,5 @@"))
        #expect(try TextDiff().compare(a, a).identical)
    }

    @Test func paragraphsIgnoreWrappingAndOptionsIgnoreCase() throws {
        let wrapped = "The quick brown\nfox jumps.\n\nSecond paragraph."
        let flowing = "The quick brown fox jumps.\n\nSecond  paragraph."
        #expect(try TextDiff(unit: .paragraph).compare(wrapped, flowing).identical)
        #expect(!(try TextDiff(unit: .line).compare(wrapped, flowing).identical))
        #expect(try TextDiff(ignoreCase: true).compare("Hello", "HELLO").identical)
        let words = try TextDiff(unit: .word, context: 1).compare("a b c d", "a b x d")
        #expect(words.hunks.first?.lines == [" b", "-c", "+x", " d"])
    }

    @Test func comparesFilesOfDifferentFormats() async throws {
        let root = try makeTempFolder()
        let a = root.appending(path: "a.txt")
        let b = root.appending(path: "b.swift")
        try Data("let x = 1\nlet y = 2\n".utf8).write(to: a)
        try Data("let x = 1\nlet y = 3\n".utf8).write(to: b)
        let result = try await call(MCPTools.diff, ["a": .string(a.path), "b": .string(b.path)], root: root)
        #expect(result.structured["identical"] == false)
        #expect(result.structured["stats"]?["added"] == 1)
        #expect(result.structured["untrusted_content"] == true)
        #expect(result.text.contains("<file-content"))
    }
}

@Suite("File tools over MCP")
struct FileToolServerTests {
    @Test func callsReportServerTimingAndDescriptionsSayWhenToUseFolio() async throws {
        let root = try makeTempFolder()
        try Data("x\n".utf8).write(to: root.appending(path: "a.txt"))
        let (server, outbox) = makeServer(roots: [root])
        await server.receive(
            [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": "folio_find", "arguments": ["paths": [.string(root.path)]]],
            ])
        let result = try #require(await outbox.response(1)?["result"])
        #expect(result["_meta"]?["folio/duration_ms"]?.int != nil)
        #expect(result["structuredContent"]?["count"] == 1)
        for tool in [MCPTools.sheet, MCPTools.find, MCPTools.pdfForm, MCPTools.docxFill, MCPTools.diff] {
            #expect(tool.definition["description"]?.string?.hasPrefix("Use instead of") == true, "\(tool.name)")
        }
    }
}
