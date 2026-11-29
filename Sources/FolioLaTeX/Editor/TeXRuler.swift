import AppKit
import FolioCode

/// The gutter: line numbers, a proofreader's mark beside lines with problems, and a fold
/// chevron beside sections and environments that span several lines.
final class TeXRuler: NSRulerView {
    weak var controller: LaTeXController?
    var font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular) {
        didSet { updateThickness(force: true) }
    }
    private var digits = 0
    static let markWidth: CGFloat = 14
    static let foldWidth: CGFloat = 14

    init(textView: TeXTextView, scrollView: NSScrollView) {
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        reservedThicknessForMarkers = 0
        reservedThicknessForAccessoryView = 0
        // VoiceOver reads problems from the Problems list and the line itself, not the gutter.
        setAccessibilityElement(false)
        updateThickness(force: true)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Not used from nibs") }

    override var isFlipped: Bool { true }

    func updateThickness(force: Bool = false) {
        let count = controller?.highlighter.lines.count ?? 1
        let needed = max(3, String(count).count)
        guard force || needed != digits else { return }
        digits = needed
        let digitWidth = ("8" as NSString).size(withAttributes: [.font: font]).width
        ruleThickness = ceil(Self.markWidth + CGFloat(digits) * digitWidth + 8 + Self.foldWidth)
        scrollView?.tile()
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = dirtyRect.intersection(bounds)
        CodeTheme.background.setFill()
        rect.fill()
        drawHashMarksAndLabels(in: rect)
    }

    /// Visual line rects of each source line's first fragment, in ruler coordinates.
    func visibleLines() -> [(line: Int, rect: NSRect)] {
        guard let textView = clientView as? TeXTextView, let controller, let layoutManager = textView.layoutManager,
            let container = textView.textContainer
        else { return [] }
        let lines = controller.highlighter.lines
        let text = textView.text
        let origin = textView.textContainerOrigin
        let visible = textView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        var out: [(Int, NSRect)] = []
        var glyph = glyphs.location
        while glyph < NSMaxRange(glyphs) {
            var fragment = NSRange()
            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &fragment, withoutAdditionalLayout: true)
            let character = layoutManager.characterIndexForGlyph(at: glyph)
            if character == 0 || (character <= text.length && text.character(at: character - 1) == 10) {
                let top = convert(NSPoint(x: 0, y: lineRect.minY + origin.y), from: textView).y
                out.append((lines.line(containing: character), NSRect(x: 0, y: top, width: ruleThickness, height: lineRect.height)))
            }
            glyph = max(NSMaxRange(fragment), glyph + 1)
        }
        let extra = layoutManager.extraLineFragmentRect
        if !extra.isEmpty, extra.maxY >= visible.minY, extra.minY <= visible.maxY {
            let top = convert(NSPoint(x: 0, y: extra.minY + origin.y), from: textView).y
            out.append((lines.count - 1, NSRect(x: 0, y: top, width: ruleThickness, height: extra.height)))
        }
        return out
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView = clientView as? TeXTextView, let controller else { return }
        let current = controller.caretLine
        let muted: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: CodeTheme.muted.withAlphaComponent(0.75)]
        let strong: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: CodeTheme.foreground]
        let textDescender = (textView.typingAttributes[.font] as? NSFont)?.descender ?? font.descender
        let marks = controller.lineMarks
        let folds = controller.foldStarts

        for (line, lineRect) in visibleLines() where lineRect.maxY >= rect.minY && lineRect.minY <= rect.maxY {
            let baseline = lineRect.height + textDescender
            let label = "\(line + 1)" as NSString
            let attributes = line == current ? strong : muted
            let width = label.size(withAttributes: attributes).width
            label.draw(
                at: NSPoint(x: ruleThickness - Self.foldWidth - 4 - width, y: lineRect.minY + baseline - font.ascender),
                withAttributes: attributes)

            if let severity = marks[line] {
                // A proofreader's caret mark: red for errors, amber for warnings, muted for layout.
                let color = LaTeXTheme.color(severity)
                let midY = lineRect.minY + baseline - font.xHeight / 2 - 1
                let path = NSBezierPath()
                path.move(to: NSPoint(x: 4, y: midY + 4))
                path.line(to: NSPoint(x: 8, y: midY - 3))
                path.line(to: NSPoint(x: 12, y: midY + 4))
                path.lineWidth = 1.6
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                color.setStroke()
                path.stroke()
            }
            if let folded = folds[line] {
                let x = ruleThickness - Self.foldWidth + 2
                let midY = lineRect.minY + baseline - font.xHeight / 2 - 1
                let path = NSBezierPath()
                if folded {
                    path.move(to: NSPoint(x: x + 2, y: midY - 3.5))
                    path.line(to: NSPoint(x: x + 6, y: midY))
                    path.line(to: NSPoint(x: x + 2, y: midY + 3.5))
                } else {
                    path.move(to: NSPoint(x: x, y: midY - 2))
                    path.line(to: NSPoint(x: x + 4, y: midY + 2))
                    path.line(to: NSPoint(x: x + 8, y: midY - 2))
                }
                path.lineWidth = 1.3
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                CodeTheme.muted.withAlphaComponent(folded ? 0.95 : 0.55).setStroke()
                path.stroke()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let controller, let hit = visibleLines().first(where: { $0.rect.minY <= point.y && point.y < $0.rect.maxY }) else { return }
        if point.x >= ruleThickness - Self.foldWidth - 2, controller.foldStarts[hit.line] != nil {
            controller.toggleFold(atLine: hit.line)
        } else if point.x < Self.markWidth + 2, controller.lineMarks[hit.line] != nil {
            controller.revealProblem(onLine: hit.line)
        } else {
            controller.selectLine(hit.line)
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }
}
