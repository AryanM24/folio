import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import PDFKit
import Testing

@testable import FolioLaTeX

@Suite("LaTeX lexer and structure", .timeLimit(.minutes(1)))
struct TeXParsingTests {
    @Test func lexesCommandsMathAndComments() {
        let (tokens, state) = TeXLexer.tokens(of: #"See \ref{fig:a} and $x^2$ % note"#)
        let kinds = tokens.map(\.kind)
        #expect(kinds.contains(.command))
        #expect(kinds.contains(.key))
        #expect(kinds.contains(.math))
        #expect(kinds.last == .comment)
        #expect(state == .initial)
    }

    @Test func mathStateCarriesAcrossLines() {
        let first = TeXLexer.tokens(of: #"\begin{equation}"#)
        #expect(first.state.math == .environment)
        let second = TeXLexer.tokens(of: "a + b", state: first.state)
        #expect(second.tokens.allSatisfy { $0.kind == .math })
        let third = TeXLexer.tokens(of: #"\end{equation} text"#, state: second.state)
        #expect(third.state == .initial)
        let display = TeXLexer.tokens(of: #"\[ x"#)
        #expect(display.state.math == .bracket)
        #expect(TeXLexer.tokens(of: #"y \]"#, state: display.state).state.math == .none)
    }

    @Test func verbatimIgnoresCommands() {
        let open = TeXLexer.tokens(of: #"\begin{verbatim}"#)
        #expect(open.state.verbatim)
        let body = TeXLexer.tokens(of: #"\section{not a heading}"#, state: open.state)
        #expect(body.tokens.map(\.kind) == [.verbatim])
        #expect(TeXLexer.tokens(of: #"\end{verbatim}"#, state: body.state).state == .initial)
    }

    @Test func parsesStructure() {
        let source = #"""
            % !TEX root = main.tex
            \documentclass{article}
            \usepackage{amsmath, graphicx}
            \newcommand{\R}{\mathbb{R}}
            \begin{document}
            \section{Intro \emph{now}}\label{sec:intro}
            See \cref{sec:intro} and \citep[p.~4]{knuth, lamport}.
            \subsection*{Details}
            \begin{figure}
            \label{fig:a}
            \end{figure}
            \input{chapters/one}
            \bibliography{refs}
            \begin{itemize}
            \end{document}
            """#
        let s = TeXStructure.parse(source)
        #expect(s.magicRoot == "main.tex")
        #expect(s.documentClass == "article")
        #expect(s.packages == ["amsmath", "graphicx"])
        #expect(s.commands == ["R"])
        #expect(s.sections.map(\.title) == ["Intro now", "Details"])
        #expect(s.sections.map(\.line) == [5, 7])
        #expect(s.labels.map(\.key) == ["sec:intro", "fig:a"])
        #expect(s.labels[1].context == "figure")
        #expect(s.references.first?.keys == ["sec:intro"])
        #expect(s.citations.first?.keys == ["knuth", "lamport"])
        #expect(s.includes.map(\.path) == ["chapters/one"])
        #expect(s.bibliographies == ["refs"])
        #expect(s.blocks.map(\.name).contains("figure"))
        #expect(s.unmatched.map(\.name) == ["itemize"])
        let figure = try! #require(s.blocks.first { $0.name == "figure" })
        #expect(s.partner(of: figure.begin) == figure.end)
        #expect(s.folds.contains { $0.title == "figure" && $0.startLine == 8 && $0.endLine == 10 })
    }

    @Test func linesCountAcrossMultilineArguments() {
        let s = TeXStructure.parse("\\section{One\ntwo}\n\\label{x}")
        #expect(s.labels.first?.line == 2)
    }

    @Test func proseSkipsCommandsAndMath() {
        let text = #"""
            \documentclass{article}
            \usepackage{amsmath}
            \begin{document}
            \section{Two words}
            Hello \textbf{brave} world, $x = y$ and \cite{key}. % not counted
            \begin{equation} a + b \end{equation}
            \end{document}
            """#
        #expect(TeXText.wordCount(text) == 6)  // Two words / Hello brave world and
    }
}

@Suite("LaTeX autocomplete", .timeLimit(.minutes(1)))
struct TeXCompletionTests {
    func context(_ text: String) -> TeXCompletion.Context? {
        TeXCompletion.context(in: text as NSString, caret: (text as NSString).length)
    }

    @Test func detectsContexts() {
        #expect(context(#"Hello \sec"#)?.kind == .command)
        #expect(context(#"Hello \sec"#)?.prefix == "sec")
        #expect(context(#"\begin{equ"#)?.kind == .environment)
        #expect(context(#"\end{"#)?.closing == true)
        #expect(context(#"see \ref{fig:"#)?.kind == .label)
        #expect(context(#"see \ref{fig:"#)?.prefix == "fig:")
        #expect(context(#"\cite[p. 2]{knuth, lam"#)?.prefix == "lam")
        #expect(context(#"\cite[p. 2]{knuth, lam"#)?.kind == .citation)
        #expect(context(#"\includegraphics[width=3cm]{im"#)?.kind == .file)
        #expect(context(#"plain text"#) == nil)
        #expect(context(#"line break \\"#) == nil)
        #expect(context(#"\textbf{bold"#) == nil)
    }

    @Test func ranksCommandsAndUsesProject() {
        var sources = TeXCompletion.Sources()
        sources.structure = TeXStructure.parse(#"\newcommand{\sectionmark}{x} \label{sec:intro}"#)
        sources.projectLabels = [TeXStructure.Label(key: "fig:plot", line: 3, context: "figure")]
        sources.bibliography = BibTeX.parse(#"@book{knuth84, author={Donald E. Knuth}, title={The {\TeX}book}, year=1984}"#)
        let commands = TeXCompletion.items(for: context(#"\sec"#)!, sources: sources)
        #expect(commands.first?.label == "\\section")
        #expect(commands.contains { $0.label == "\\sectionmark" })
        let labels = TeXCompletion.items(for: context(#"\ref{"#)!, sources: sources)
        #expect(labels.map(\.label) == ["sec:intro", "fig:plot"])
        let cites = TeXCompletion.items(for: context(#"\cite{kn"#)!, sources: sources)
        #expect(cites.first?.label == "knuth84")
        #expect(cites.first?.detail.contains("Knuth, 1984") == true)
        var inside = sources
        inside.openEnvironment = "itemize"
        #expect(TeXCompletion.items(for: context(#"\end{"#)!, sources: inside).first?.insert == "itemize}$0")
    }

    @Test func expandsSnippets() {
        let (text, selection, stops) = TeXCatalog.expand("frac{${1:a}}{${2:b}}$0")
        #expect(text == "frac{a}{b}")
        #expect(selection == NSRange(location: 5, length: 1))
        #expect(stops == [NSRange(location: 5, length: 1), NSRange(location: 8, length: 1), NSRange(location: 10, length: 0)])
        let plain = TeXCatalog.expand("alpha")
        #expect(plain.selection == NSRange(location: 5, length: 0))
        let env = TeXCatalog.expand("itemize}\n\t\\item $1\n\\end{itemize}$0")
        #expect(env.text == "itemize}\n\t\\item \n\\end{itemize}")
        #expect(env.selection.location == 16)
    }
}

@Suite("BibTeX", .timeLimit(.minutes(1)))
struct BibTeXTests {
    @Test func parsesEntries() {
        let bib = #"""
            @comment{ignored}
            @Article{lamport94,
              author = {Leslie Lamport and Someone Else},
              title  = "{LaTeX}: A Document Preparation System",
              year   = 1994,
              journal = {J} # {ournal},
            }
            @misc(web, title={A {braced} title}, author={Doe, Jane and Roe, R. and Poe, P.})
            """#
        let entries = BibTeX.parse(bib)
        #expect(entries.map(\.key) == ["lamport94", "web"])
        #expect(entries[0].type == "article")
        #expect(entries[0].year == "1994")
        #expect(entries[0].fields["journal"] == "Journal")
        #expect(entries[0].shortAuthors == "Lamport and Else")
        #expect(entries[1].shortAuthors == "Doe et al.")
        #expect(entries[1].title == "A braced title")
    }
}

@Suite("TeX log parser", .timeLimit(.minutes(1)))
struct TeXLogTests {
    /// From a real Tectonic run (XeTeX log, files named without their extension).
    static let tectonicLog = #"""
        This is XeTeX, Version 3.141592653-2.6-0.999994 (Tectonic) (preloaded format=latex 2026.7.27)
        (main.tex
        LaTeX2e <2021-11-15> patch level 1
        (article.cls
        Document Class: article 2021/10/04 v1.4n Standard LaTeX document class
        (size10.clo
        File: size10.clo 2021/10/04 v1.4n Standard LaTeX file (size option)
        )) (amsmath.sty
        Package: amsmath 2021/10/15 v2.17l AMS math features
        )
        No file main.aux.

        LaTeX Warning: Reference `sec:mising' on page 1 undefined on input line 5.


        LaTeX Warning: Citation `knuht' on page 1 undefined on input line 5.

        ! Undefined control sequence.
        l.7 \sectoin
                    {Intro}
        The control sequence at the end of the top line
        of your error message was never \def'ed.

        ! Undefined control sequence.
        l.8 \includegraphics
                            {plot}
        (chap
        Overfull \hbox (76.66pt too wide) detected at line 3
        \TU/lmr/m/n/10 wide wide wide wide
         []

        ) [1

        ] (main.aux)

        LaTeX Warning: There were undefined references.

         )
        Output written on main.xdv (1 page, 1384 bytes).
        """#

    @Test func parsesTectonicLog() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-latex-log-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appending(path: "chap.tex"))
        var known = TeXLog.Known()
        known.labels = ["sec:missing"]
        known.citations = ["knuth"]
        let d = TeXLog.parse(Self.tectonicLog, rootFolder: folder, known: known)

        let ref = try #require(d.first { $0.raw.hasPrefix("Reference") })
        #expect(ref.severity == .warning)
        #expect(ref.line == 5)
        #expect(ref.file == "main.tex")
        #expect(ref.fix == .replaceKey(old: "sec:mising", new: "sec:missing"))
        #expect(ref.message.contains("no \\label{sec:mising}"))

        let cite = try #require(d.first { $0.raw.hasPrefix("Citation") })
        #expect(cite.fix == .replaceKey(old: "knuht", new: "knuth"))

        let typo = try #require(d.first { $0.line == 7 })
        #expect(typo.severity == .error)
        #expect(typo.fix == .replaceCommand(old: "sectoin", new: "section"))
        #expect(typo.message.contains("Did you mean \\section?"))

        let package = try #require(d.first { $0.line == 8 })
        #expect(package.fix == .addPackage("graphicx"))

        let box = try #require(d.first { $0.severity == .badbox })
        #expect(box.file == "chap")
        #expect(box.line == 3)
        #expect(box.message.contains("76.66 pt"))
        // The "There were undefined references" summary isn't repeated as its own warning.
        #expect(!d.contains { $0.raw.hasPrefix("There were") })
    }

    @Test func parsesFileLineErrors() {
        let log = #"""
            (./main.tex
            ./chapters/one.tex:12: Missing $ inserted.
            <inserted text>
            l.12 x^
                   2
            ./main.tex:30: LaTeX Error: \begin{itemize} on input line 22 ended by \end{document}.
            ! LaTeX Error: File `fancything.sty' not found.
            ./main.tex:40: LaTeX Error: Environment alig undefined.
            )
            """#
        let d = TeXLog.parse(log)
        #expect(d.first?.file == "./chapters/one.tex")
        #expect(d.first?.line == 12)
        #expect(d.first?.message.contains("inside math") == true)
        let mismatch = d.first { $0.line == 30 }
        #expect(mismatch?.fix == .insertEnd("itemize"))
        #expect(mismatch?.message.contains("opened on line 22") == true)
        #expect(d.contains { $0.message.contains("fancything package isn’t installed") })
        #expect(d.contains { $0.line == 40 && $0.message.contains("no environment called “alig”") })
    }

    @Test func parsesTectonicStderr() {
        let stderr = """
            note: Running TeX ...
            error: main.tex:7: Undefined control sequence
            warning: chap:3: Overfull \\hbox (76.66pt too wide) detected at line 3
            error: t.tex:1: ! LaTeX Error: File `tikz.sty' not found.
            error: the XeTeX engine had an unrecoverable error
            """
        let d = TeXLog.parseTectonicOutput(stderr)
        #expect(d.count == 3)
        #expect(d[1].severity == .badbox)
        #expect(d[2].message.contains("tikz package isn’t installed"))
    }

    @Test func didYouMean() {
        #expect(TeXLog.nearest("sectoin", in: ["section", "subsection"]) == "section")
        #expect(TeXLog.nearest("xyzzy", in: ["section"]) == nil)
        #expect(TeXLog.levenshtein("kitten", "sitting") == 3)
    }
}

@Suite("SyncTeX", .timeLimit(.minutes(1)))
struct SyncTeXTests {
    static let sample = """
        SyncTeX Version:1
        Input:1:/tmp/proj/main.tex
        Input:2:/tmp/proj/chap.tex
        Output:pdf
        Magnification:1000
        Unit:1
        X Offset:0
        Y Offset:0
        Content:
        !261
        {1
        [1,9:4736287,46220575:26673152,41484288,0
        (1,4:8799519,8865055:22609920,647391,5661
        g1,4:8799519,8865055
        k1,4:31409439,8865055:18800131
        )
        (1,6:8799519,10301145:22609920,491520,163839
        g1,5:10492314,10301145
        x1,6:20277687,10812688
        )
        (2,3:8799519,20000000:22609920,491520,163839
        )
        ]
        }1
        {2
        (2,9:8799519,8865055:22609920,647391,5661
        )
        }2
        """

    @Test func readsAndSearches() throws {
        let sync = SyncTeX(data: Data(Self.sample.utf8))
        #expect(sync.inputs.count == 2)
        #expect(sync.records.contains { $0.kind == .point && $0.line == 4 })
        // The kern record has a width but no column field.
        let kern = try #require(sync.records.first { $0.x > 400 && $0.line == 4 })
        #expect(abs(kern.y - 8865055 / 65536 * 72 / 72.27) < 0.01)

        let forward = try #require(sync.forward(file: URL(filePath: "/tmp/proj/chap.tex"), line: 3))
        #expect(forward.page == 0)
        #expect(abs(forward.rect.minX - 8799519 / 65536 * 72 / 72.27) < 0.5)
        // Line 1 makes no output in chap.tex: the next typeset line is used.
        #expect(sync.forward(file: URL(filePath: "/tmp/proj/chap.tex"), line: 1)?.page == 0)
        #expect(sync.forward(file: URL(filePath: "/tmp/proj/chap.tex"), line: 5)?.page == 1)

        let y = 8865055.0 / 65536 * 72 / 72.27
        let x = 9_000_000.0 / 65536 * 72 / 72.27
        let inverse = try #require(sync.inverse(page: 0, point: CGPoint(x: x, y: y - 2)))
        #expect(inverse.file == "/tmp/proj/main.tex")
        #expect(inverse.line == 4)
    }

    @Test func gunzips() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "folio-synctex-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = folder.appending(path: "a.synctex")
        try Data(Self.sample.utf8).write(to: plain)
        let gzip = Process()
        gzip.executableURL = URL(filePath: "/usr/bin/gzip")
        gzip.arguments = ["-k", plain.path]
        try gzip.run()
        gzip.waitUntilExit()
        let sync = try #require(SyncTeX(url: folder.appending(path: "a.synctex.gz")))
        #expect(sync.records.count == SyncTeX(data: Data(Self.sample.utf8)).records.count)
    }
}

@Suite("Math preview", .timeLimit(.minutes(1)))
struct MathRenderTests {
    @Test func laysOutCommonMath() {
        let simple = MathRender.layout("x")
        let fraction = MathRender.layout(#"\frac{a+b}{c}"#)
        #expect(fraction.size.height > simple.size.height * 1.4)
        let sum = MathRender.layout(#"\sum_{i=1}^{n} i^2 = \frac{n(n+1)(2n+1)}{6}"#)
        #expect(sum.size.width > fraction.size.width)
        let matrix = MathRender.layout(#"\begin{pmatrix} a & b \\ c & d \end{pmatrix}"#)
        #expect(matrix.size.height > simple.size.height * 1.5)
        // Unknown commands and broken input still draw something and never hang.
        #expect(MathRender.layout(#"\notacommand{x"#).size.width > 10)
        #expect(MathRender.layout(String(repeating: "{", count: 200)).size.width >= 0)
    }

    @Test func imagesHaveAccessibleDescriptions() {
        let image = MathRender.image(#"x^2 + 1"#)
        #expect(image.size.width > 0)
        #expect(image.accessibilityDescription?.contains("squared") == true)
    }

    @Test func mathAlphabets() {
        #expect(MathAlphabet.map("R", style: "mathbb") == "ℝ")
        #expect(MathAlphabet.map("L", style: "mathcal") == "ℒ")
        #expect(MathAlphabet.italic("h") == "ℎ")
    }
}

@Suite("Spell check ranges", .timeLimit(.minutes(1)))
struct ProseRangeTests {
    func prose(_ line: String) -> [String] {
        let units = Array(line.utf16)
        let ranges = units.withUnsafeBufferPointer { TeXText.proseRanges($0, state: .initial).ranges }
        return ranges.map { (line as NSString).substring(with: $0) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    @Test func skipsOptionsAndColumnSpecs() {
        #expect(prose(#"\begin{table}[htbp]"#) == [])
        #expect(prose(#"\begin{tabular}{lrr} Words"#) == ["Words"])
        #expect(prose(#"\section{A title} then text"#) == ["A title", "then text"])
        #expect(prose(#"See $x$ and \cite{key}."#) == ["See", "and", "."])
    }
}

/// The OS sandbox, not the static parse, is what keeps a document out of the home folder.
@Suite("Compile sandbox", .timeLimit(.minutes(2)), .enabled(if: !TeXEngine.detect().isEmpty))
struct CompileSandboxTests {
    @Test func macroBuiltInputCannotReadTheHomeFolder() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let secretFolder = home.appending(path: "Library/Caches/folio-sandbox-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: secretFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: secretFolder) }
        try "SECRETWORD".write(to: secretFolder.appending(path: "secret.tex"), atomically: true, encoding: .utf8)

        let project = FileManager.default.temporaryDirectory.appending(path: "folio-sandbox-project-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: project) }
        let root = project.appending(path: "main.tex")
        // The path is assembled by a macro, so no static check could see it.
        let path = secretFolder.appending(path: "secret").path
        let head = String(path.prefix(path.count / 2)), tail = String(path.dropFirst(path.count / 2))
        try "\\documentclass{article}\\def\\a{\(head)}\\def\\b{\(tail)}\\begin{document}Visible \\input{\\a\\b}\\end{document}"
            .write(to: root, atomically: true, encoding: .utf8)

        let engine = try #require(TeXEngine.detect().first)
        let result = try await TeXCompiler.compile(TeXCompiler.Request(root: root, engine: engine))
        if result.needsDownloads { return }
        #expect(!result.log.contains("SECRETWORD"))
        if let pdf = result.pdf, let text = PDFDocument(url: pdf)?.string {
            #expect(text.contains("Visible"))
            #expect(!text.contains("SECRETWORD"))
        }
    }

    @Test func profileAllowsOnlyTheProjectInHome() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let profile = TeXCompiler.sandboxProfile(
            project: URL(filePath: home + "/Papers/thesis"), output: URL(filePath: "/tmp/out"),
            engine: URL(filePath: "/opt/homebrew/bin/tectonic"))
        #expect(profile.contains("(deny file-read-data (subpath \"\(home)\")"))
        #expect(profile.contains("(subpath \"\(home)/Papers/thesis\")"))
        #expect(!profile.contains("(subpath \"\(home)/Documents\")"))
        // Writes: only the build folder; the shared Tectonic cache stays read-only without downloads.
        #expect(!profile.contains("(allow file-write* (subpath \"/tmp/out\") (subpath"))
        // A project straight in Documents opens only its own files, not the whole folder.
        let documents = URL(filePath: home + "/Documents")
        let broad = TeXCompiler.sandboxProfile(
            project: documents, output: URL(filePath: "/tmp/out"), engine: URL(filePath: "/opt/homebrew/bin/tectonic"),
            projectFiles: [documents.appending(path: "paper.tex")])
        #expect(!broad.contains("(subpath \"\(home)/Documents\")"))
        #expect(broad.contains("(literal \"\(home)/Documents/paper.tex\")"))
        // Paths from \\input that leave the folder never become allow rules.
        let escaping = TeXCompiler.sandboxProfile(
            project: documents, output: URL(filePath: "/tmp/out"), engine: URL(filePath: "/opt/homebrew/bin/tectonic"),
            projectFiles: [documents.appending(path: "../.ssh/id_ed25519"), URL(filePath: home + "/Pictures/x.png")])
        #expect(!escaping.contains(".ssh"))
        #expect(!escaping.contains("Pictures"))
    }
}
