import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import Testing

@testable import FolioLaTeX

/// A 100-page paper (about 6 000 lines) must open fast and type without lag.
@Suite("LaTeX editor speed", .timeLimit(.minutes(1)))
struct LaTeXPerformanceTests {
    @Test @MainActor func hundredPagesStayFast() throws {
        let body = LaTeXSnapshotTests.paper.replacingOccurrences(of: "\\end{document}", with: "")
        let text = String(repeating: body, count: 150) + "\\end{document}\n"
        let document = LaTeXDocument()
        document.setInitialText(text)
        let controller = LaTeXController()
        let clock = ContinuousClock()
        let open = clock.measure {
            let scroll = controller.makeScrollView(document: document, fontSize: 13)
            scroll.frame = NSRect(x: 0, y: 0, width: 800, height: 900)
            scroll.tile()
            let view = controller.textView!
            view.layoutManager!.ensureLayout(forBoundingRect: view.visibleRect, in: view.textContainer!)
            controller.colorizeVisible()
        }
        let view = try #require(controller.textView)
        view.setSelectedRange(NSRange(location: (text as NSString).length / 2, length: 0))
        view.scrollRangeToVisible(view.selectedRange())
        let typing =
            clock.measure {
                for _ in 0..<20 {
                    view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
                    view.layoutManager!.ensureLayout(forBoundingRect: view.visibleRect, in: view.textContainer!)
                    controller.colorizeVisible()
                }
            } / 20
        let parse = clock.measure {
            _ = TeXStructure.parse(text); _ = TeXText.wordCount(text)
        }
        // Generous for debug builds on CI; release is several times faster.
        #expect(open < .seconds(2), "open \(open)")
        #expect(typing < .milliseconds(16), "keystroke \(typing)")
        #expect(parse < .milliseconds(500), "parse \(parse)")
    }
}
