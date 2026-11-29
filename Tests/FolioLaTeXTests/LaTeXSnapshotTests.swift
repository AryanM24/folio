import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioKit
import PDFKit
import SwiftUI
import Testing

@testable import FolioLaTeX

/// Renders the LaTeX editor and its sheets to PNGs, like `WorkflowSnapshotTests`. Off by default:
/// `FOLIO_CONVERT_SNAPSHOTS=build/snapshots swift test --filter LaTeXSnapshotTests` (add `FOLIO_APPEARANCE=dark`).
@Suite("LaTeX snapshots", .serialized, .enabled(if: ProcessInfo.processInfo.environment["FOLIO_CONVERT_SNAPSHOTS"] != nil))
struct LaTeXSnapshotTests {
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FOLIO_CONVERT_SNAPSHOTS"] ?? "/tmp")
    let dark = ProcessInfo.processInfo.environment["FOLIO_APPEARANCE"] == "dark"

    static let paper = #"""
        \documentclass[11pt]{article}
        \usepackage{amsmath, amssymb}
        \usepackage{graphicx}
        \usepackage{booktabs}

        \title{Sparse Attention at Scale}
        \author{Ada Moreno}
        \date{March 2026}

        \begin{document}
        \maketitle

        \begin{abstract}
        We show that block-sparse attention keeps 98\% of dense accuracy while
        cutting memory by a factor of four on sequences up to 64k tokens.
        \end{abstract}

        \section{Introduction}\label{sec:intro}
        Attention costs $O(n^2)$ in the sequence length $n$. Section~\ref{sec:method}
        replaces the dense score matrix with blocks, as in \cite{child2019}.

        \section{Method}\label{sec:method}
        For a query $q_i$ the attention weights are
        \begin{equation}
          a_{ij} = \frac{\exp(q_i^\top k_j / \sqrt{d})}{\sum_{l \in B(i)} \exp(q_i^\top k_l / \sqrt{d})}
          \label{eq:attn}
        \end{equation}
        where $B(i)$ is the set of blocks query $i$ may see.

        \subsection{Block layout}
        Each block holds $b = 64$ tokens, and \textbf{local} blocks are always kept.
        \sectoin{Results}
        Table~\ref{tab:main} compares accuracy and memory.

        \begin{table}[htbp]
          \centering
          \caption{Accuracy and peak memory at 64k tokens}\label{tab:main}
          \begin{tabular}{lrr}
            \toprule
            Model  & Accuracy & Memory (GB) \\
            \midrule
            Dense  & 91.4     & 38.2        \\
            Sparse & 89.6     & 9.1         \\
            \bottomrule
          \end{tabular}
        \end{table}

        \end{document}

        """#

    /// A document on disk, compiled with whatever engine this Mac has.
    @MainActor func makeController(compile: Bool) async throws -> (LaTeXController, LaTeXDocument, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "folio-latex-snap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appending(path: "figures"), withIntermediateDirectories: true)
        let url = dir.appending(path: "paper.tex")
        try Self.paper.write(to: url, atomically: true, encoding: .utf8)
        try "@article{child2019, author={Rewon Child and others}, title={Generating Long Sequences with Sparse Transformers}, year=2019}"
            .write(to: dir.appending(path: "refs.bib"), atomically: true, encoding: .utf8)
        try Data().write(to: dir.appending(path: "figures/blocks.pdf"))
        let document = LaTeXDocument()
        document.setInitialText(Self.paper)
        let controller = LaTeXController()
        controller.fileURL = url
        controller.project = TeXProject.load(for: url, text: Self.paper)
        controller.structure = TeXStructure.parse(Self.paper)
        if compile, let engine = TeXEngine.detect().first {
            var request = TeXCompiler.Request(root: url, engine: engine)
            request.allowDownloads = true  // a dev Mac: let Tectonic cache the packages once
            request.known = TeXLog.Known()
            request.known.labels = controller.structure.labels.map(\.key)
            request.known.citations = ["child2019"]
            let result = try await TeXCompiler.compile(request)
            controller.apply(result)
        }
        return (controller, document, dir)
    }

    @Test @MainActor func editor() async throws {
        let (controller, document, dir) = try await makeController(compile: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let screen = LaTeXEditorScreen(document: document, controller: controller)
        try await write(screen.frame(width: 1440, height: 900), "latex-editor", settle: 1.5) {
            controller.selectLine(21)
            controller.showInPDF()
        }
        let problems = LaTeXEditorScreen(document: document, controller: controller, initialTab: .problems)
        try await write(problems.frame(width: 1440, height: 900), "latex-problems", settle: 1.5)
    }

    @Test @MainActor func noEngine() async throws {
        let (controller, document, dir) = try await makeController(compile: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        controller.engine = nil
        try await write(
            LaTeXEditorScreen(document: document, controller: controller, initialTab: .files).frame(width: 1280, height: 800), "latex-setup"
        )
        try await write(EngineSetup(controller: controller), "latex-setup-sheet")
    }

    @Test @MainActor func completion() async throws {
        let (controller, _, dir) = try await makeController(compile: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        var sources = TeXCompletion.Sources()
        sources.structure = controller.structure
        let context = TeXCompletion.context(in: #"\sec"# as NSString, caret: 4)!
        controller.completion = LaTeXController.Completion(
            context: context, items: TeXCompletion.items(for: context, sources: sources), selected: 0)
        try await write(CompletionList(controller: controller).frame(width: 440, height: 160).padding(20), "latex-completion")
        let refs = TeXCompletion.context(in: #"\ref{"# as NSString, caret: 5)!
        controller.completion = LaTeXController.Completion(
            context: refs, items: TeXCompletion.items(for: refs, sources: sources), selected: 1)
        try await write(CompletionList(controller: controller).frame(width: 440, height: 160).padding(20), "latex-completion-labels")
    }

    @Test @MainActor func sheets() async throws {
        let (controller, _, dir) = try await makeController(compile: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let math = (
            range: NSRange(location: 0, length: 0),
            latex: #"a_{ij} = \frac{\exp(q_i^\top k_j / \sqrt{d})}{\sum_{l \in B(i)} \exp(q_i^\top k_l / \sqrt{d})}"#
        )
        try await write(EquationEditor(controller: controller, initial: math), "latex-equation")
        try await write(TableBuilder(controller: controller), "latex-table")
        try await write(TemplatePicker(controller: controller) {}.frame(width: 900, height: 640), "latex-templates")
        var options = MathRender.Options()
        options.fontSize = 22
        options.color = dark ? .white : .black
        try await write(
            MathPreviewBubble(image: MathRender.image(#"\int_0^\infty e^{-x^2}\,dx = \frac{\sqrt{\pi}}{2}"#, options: options), latex: "")
                .heroOverlay(),
            "latex-hover")
        let gallery = [
            #"\hat{x} + \vec{v} \cdot \bar{y} - \tilde{z} = \dot{a}"#,
            #"f(x) = \begin{cases} x^2 & x \geq 0 \\ -x & \text{otherwise} \end{cases}"#,
            #"\mathbb{R}^n \to \mathcal{L}(V), \quad \lim_{n \to \infty} \left( 1 + \frac{1}{n} \right)^n = e"#,
            #"\begin{pmatrix} \cos\theta & -\sin\theta \\ \sin\theta & \cos\theta \end{pmatrix}"#,
        ]
        try await write(
            VStack(alignment: .leading, spacing: 16) {
                ForEach(gallery, id: \.self) { Image(nsImage: MathRender.image($0, options: options)) }
            }.padding(24), "latex-math-gallery")
    }

    @MainActor private func write<V: View>(_ view: V, _ name: String, settle: Double = 0.6, before: (() -> Void)? = nil) async throws {
        let root = view.background(Hero.background).environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        try await Task.sleep(for: .milliseconds(400))
        before?()
        try await Task.sleep(for: .seconds(settle))
        host.layoutSubtreeIfNeeded()
        // Offscreen windows never get a display pass, so finish text layout before capturing.
        func finishText(_ view: NSView) {
            if let text = view as? NSTextView, let manager = text.layoutManager, let container = text.textContainer {
                manager.ensureLayout(for: container)
                text.needsDisplay = true
            }
            view.subviews.forEach(finishText)
        }
        finishText(host)
        host.display()
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        // PDFKit draws pages as asynchronous tiles that cacheDisplay can't see: paint the
        // visible pages into the image where the PDF view shows them.
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            func paintPDFs(_ view: NSView) {
                if let pdfView = view as? PDFView {
                    let clip = pdfView.convert(pdfView.bounds, to: host)
                    for page in pdfView.visiblePages {
                        let box = page.bounds(for: .mediaBox)
                        let rect = pdfView.convert(pdfView.convert(box, from: page), to: host)
                        let flipped =
                            host.isFlipped
                            ? NSRect(x: rect.minX, y: host.bounds.height - rect.maxY, width: rect.width, height: rect.height) : rect
                        let clipRect =
                            host.isFlipped
                            ? NSRect(x: clip.minX, y: host.bounds.height - clip.maxY, width: clip.width, height: clip.height) : clip
                        let cg = context.cgContext
                        cg.saveGState()
                        cg.clip(to: clipRect)
                        cg.translateBy(x: flipped.minX, y: flipped.minY)
                        cg.scaleBy(x: flipped.width / box.width, y: flipped.height / box.height)
                        page.draw(with: .mediaBox, to: cg)
                        cg.restoreGState()
                    }
                }
                view.subviews.forEach(paintPDFs)
            }
            paintPDFs(host)
            NSGraphicsContext.restoreGraphicsState()
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(rep.representation(using: .png, properties: [:])).write(
            to: folder.appending(path: name + (dark ? "-dark" : "") + ".png"))
    }
}
