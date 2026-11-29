import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioConvert
import FolioLaTeX
import Testing

@testable import FolioAgent

@Suite("folio_latex", .timeLimit(.minutes(3)))
struct LaTeXToolTests {
    func project() throws -> URL {
        let dir = try makeTempFolder()
        try #"""
            \documentclass{article}
            \begin{document}
            \section{Intro}\label{sec:intro}
            See \ref{sec:intro}, \ref{sec:gone} and \cite{knuth84}.
            \input{chapters/one}
            \input{missing}
            \begin{itemize}
            \item One
            \end{document}
            """#.write(to: dir.appending(path: "main.tex"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: dir.appending(path: "chapters"), withIntermediateDirectories: true)
        try #"\subsection{Detail}\label{sec:detail} Words in the chapter."#.write(
            to: dir.appending(path: "chapters/one.tex"), atomically: true, encoding: .utf8)
        try "@book{knuth84, author={Donald Knuth}, title={The TeXbook}, year=1984}".write(
            to: dir.appending(path: "refs.bib"), atomically: true, encoding: .utf8)
        return dir
    }

    @Test func checksWithoutCompiling() async throws {
        let dir = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        var request = Agent.LaTeXOptions()
        request.action = .check
        request.path = dir.appending(path: "main.tex").path
        let output = await Agent.latex(request, context: ToolContext(policy: PathPolicy(roots: [dir])))
        #expect(!output.isError)
        let problems = output.structured["problems"]?.array ?? []
        let messages = problems.compactMap { $0["message"]?.string }
        #expect(messages.contains { $0.contains("sec:gone") })
        #expect(!messages.contains { $0.contains("sec:intro") })
        #expect(messages.contains { $0.contains("\\begin{itemize} has no \\end{itemize}") })
        #expect(messages.contains { $0.contains("missing") && $0.contains("doesn’t exist") })
        #expect(!messages.contains { $0.contains("knuth84") })
        #expect(problems.first { $0["message"]?.string?.contains("sec:gone") == true }?["line"] == .int(4))
        #expect(output.structured["outline"]?.array?.count == 1)
        #expect((output.structured["words"]?.int ?? 0) > 3)
        #expect(output.structured["labels"]?.array?.contains(.string("sec:detail")) == true)
    }

    @Test func rejectsPathsOutsideAllowedFolders() async throws {
        let dir = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        let other = try makeTempFolder()
        defer { try? FileManager.default.removeItem(at: other) }
        var request = Agent.LaTeXOptions()
        request.path = dir.appending(path: "main.tex").path
        let output = await Agent.latex(request, context: ToolContext(policy: PathPolicy(roots: [other])))
        #expect(output.isError)
    }

    @Test func refusesIncludesOutsideAllowedFolders() async throws {
        let dir = try makeTempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let project = dir.appending(path: "project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        for target in ["../secret", "/etc/hosts"] {
            try "\\documentclass{article}\\begin{document}\\input{\(target)}\\end{document}".write(
                to: project.appending(path: "main.tex"), atomically: true, encoding: .utf8)
            for action in [Agent.LaTeXOptions.Action.check, .compile] {
                var request = Agent.LaTeXOptions()
                request.action = action
                request.path = project.appending(path: "main.tex").path
                let output = await Agent.latex(request, context: ToolContext(policy: PathPolicy(roots: [project])))
                #expect(output.isError, "\(target) \(action)")
            }
        }
    }

    @Test func listsEngines() async {
        var request = Agent.LaTeXOptions()
        request.action = .engines
        let output = await Agent.latex(request, context: ToolContext(policy: PathPolicy(roots: [])))
        #expect(output.structured["engines"]?.array != nil)
    }

    /// Needs a TeX engine on this Mac (latexmk or Tectonic with article/amsmath cached).
    @Test(.enabled(if: !TeXEngine.detect().isEmpty)) func compilesAndReportsErrorsAtLines() async throws {
        let dir = try makeTempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"""
            \documentclass{article}
            \begin{document}
            \section{Intro}
            Hello.
            \sectoin{Typo}
            \end{document}
            """#.write(to: dir.appending(path: "paper.tex"), atomically: true, encoding: .utf8)
        let out = dir.appending(path: "out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var request = Agent.LaTeXOptions()
        request.path = dir.appending(path: "paper.tex").path
        request.output = out.path
        let output = await Agent.latex(request, context: ToolContext(policy: PathPolicy(roots: [dir])))
        if output.structured["needs_downloads"] == .bool(true) { return }  // a fresh Tectonic cache: nothing to check offline
        let errors = output.structured["errors"]?.array ?? []
        let typo = try #require(errors.first { $0["line"] == .int(5) })
        #expect(typo["fix"]?.string == "Change to \\section")
        #expect(typo["file"]?.string?.hasSuffix("paper.tex") == true)
        #expect(output.structured["ok"] == .bool(false))
        // continue-on-errors / -f still produce a PDF, copied out of the cache.
        if let pdf = output.structured["pdf"]?.string {
            #expect(pdf.hasPrefix(out.path))
            #expect(FileManager.default.fileExists(atPath: pdf))
        }
    }

    @Test func reachableFromScriptsAndTheServer() {
        #expect(MCPTools.callable.contains { $0.name == "folio_latex" })
        #expect(CLI.commands.contains { $0.name == "latex" })
    }
}
