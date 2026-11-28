import AppKit
import PDFKit

/// Prints text onto pages as real (vector, selectable) content: page numbers and
/// watermarks. Drawing happens in display space (see ``Geometry/displayToPage(crop:rotation:)``),
/// so the text is upright and at the visual bottom even on rotated pages.
nonisolated enum PageStamper {
    /// Where page numbers sit, measured from the visual bottom edge.
    static let numberBaseline: CGFloat = 24

    /// "3 of 12"-style label for page `index` (0-based) of `count`.
    static func pageLabel(index: Int, count: Int) -> String {
        "\(index + 1) of \(count)"
    }

    /// A copy of `page` with `label` centred at its visual bottom.
    static func numbered(_ page: PDFPage, label: String) -> PDFPage? {
        stamped(page) { context, size in
            TextDrawing.draw(
                label, in: context,
                center: CGPoint(x: size.width / 2, y: numberBaseline),
                fontSize: 10, color: CGColor(gray: 0.35, alpha: 1)
            )
        }
    }

    /// A copy of `page` with `text` across its middle, diagonal and translucent.
    static func watermarked(_ page: PDFPage, text: String) -> PDFPage? {
        stamped(page) { context, size in
            let diagonal = (size.width * size.width + size.height * size.height).squareRoot()
            // Bold glyphs average ~0.6 em, so this spans ~60 % of the diagonal at any length.
            let fontSize = max(12, diagonal / CGFloat(max(text.count, 1)))
            TextDrawing.draw(
                text, in: context,
                center: CGPoint(x: size.width / 2, y: size.height / 2),
                fontSize: fontSize, color: CGColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 0.18),
                weight: .bold, angle: atan2(size.height, size.width)
            )
        }
    }

    // MARK: Headers, footers and Bates numbers

    /// The six places a header or footer can go.
    enum Slot: String, CaseIterable, Sendable {
        case topLeft = "top_left", topCenter = "top_center", topRight = "top_right"
        case bottomLeft = "bottom_left", bottomCenter = "bottom_center", bottomRight = "bottom_right"

        var title: String {
            switch self {
            case .topLeft: "Top left"
            case .topCenter: "Top center"
            case .topRight: "Top right"
            case .bottomLeft: "Bottom left"
            case .bottomCenter: "Bottom center"
            case .bottomRight: "Bottom right"
            }
        }
        var isTop: Bool { [.topLeft, .topCenter, .topRight].contains(self) }
        /// 0 left, 0.5 centre, 1 right.
        var alignment: CGFloat {
            switch self {
            case .topLeft, .bottomLeft: 0
            case .topCenter, .bottomCenter: 0.5
            case .topRight, .bottomRight: 1
            }
        }
    }

    /// Headers and footers for a set of files. Templates take tokens: `{page}`, `{pages}`,
    /// `{date}`, `{file}` and `{bates:PREFIX:000001}`, a number that keeps counting across
    /// every page of every file, padded to the width of its start value.
    struct Layout: Sendable {
        var texts: [Slot: String] = [:]
        var fontSize: CGFloat = 9
        var isEmpty: Bool { texts.values.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    /// Where the stamp's info comes from, for one page.
    struct Context: Sendable {
        /// 1-based, within the file.
        var page: Int
        var pages: Int
        var file: String
        var date: String
        /// 0-based, across all files: the Bates offset.
        var sequence: Int
    }

    nonisolated(unsafe) private static let batesToken = /\{bates(?::([^:}]*))?(?::(\d+))?\}/

    /// `template` with its tokens filled in.
    static func expand(_ template: String, _ context: Context) -> String {
        var text = template.replacing(batesToken) { match in
            let prefix = match.1.map(String.init) ?? ""
            let start = match.2.map(String.init) ?? "000001"
            let number = String((Int(start) ?? 1) + context.sequence)
            return prefix + String(repeating: "0", count: max(0, start.count - number.count)) + number
        }
        text = text.replacingOccurrences(of: "{pages}", with: String(context.pages))
        text = text.replacingOccurrences(of: "{page}", with: String(context.page))
        text = text.replacingOccurrences(of: "{date}", with: context.date)
        return text.replacingOccurrences(of: "{file}", with: context.file)
    }

    /// Distance from the visual edge to the text's centre line.
    static let edgeMargin: CGFloat = 24

    /// A copy of `page` with the layout's texts, filled in for `context`, at its visual edges.
    static func headed(_ page: PDFPage, layout: Layout, context: Context) -> PDFPage? {
        stamped(page) { drawing, size in
            for (slot, template) in layout.texts {
                let text = expand(template, context)
                guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                let x = edgeMargin * 1.5 + (size.width - edgeMargin * 3) * slot.alignment
                let y = slot.isTop ? size.height - edgeMargin : edgeMargin
                TextDrawing.draw(
                    text, in: drawing, center: CGPoint(x: x, y: y), fontSize: layout.fontSize, color: CGColor(gray: 0.2, alpha: 1),
                    alignment: slot.alignment)
            }
        }
    }

    /// Rebuilds `page`, handing `draw` a context in display space and the display size.
    private static func stamped(_ page: PDFPage, draw: @escaping (CGContext, CGSize) -> Void) -> PDFPage? {
        let crop = page.bounds(for: .cropBox)
        let transform = Geometry.displayToPage(crop: crop, rotation: page.rotation)
        let size = Geometry.displaySize(crop: crop, rotation: page.rotation)
        return PageRebuilder.rebuild(page) { context in
            context.saveGState()
            context.concatenate(transform)
            draw(context, size)
            context.restoreGState()
        }
    }
}
