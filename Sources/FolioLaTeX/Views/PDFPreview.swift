import AppKit
import FolioKit
import PDFKit
import SwiftUI

/// The compiled PDF. Double-click (or ⌘-click) jumps to the source; ``LaTeXController/pdfTarget``
/// scrolls here and briefly marks the line. Reloads keep the reading position.
struct PDFPreview: NSViewRepresentable {
    let controller: LaTeXController

    func makeNSView(context: Context) -> SyncPDFView {
        let view = SyncPDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view.backgroundColor = NSColor(name: nil) { $0.isDark ? NSColor(white: 0.07, alpha: 1) : NSColor(white: 0.93, alpha: 1) }
        view.onSync = { [weak controller] page, point in controller?.syncFromPDF(page: page, point: point) }
        view.setAccessibilityLabel("PDF preview")
        view.setAccessibilityHelp("Double-click a line to jump to its source")
        return view
    }

    func updateNSView(_ view: SyncPDFView, context: Context) {
        if view.revision != controller.pdfRevision, let pdf = controller.pdf {
            view.revision = controller.pdfRevision
            view.replace(with: pdf)
        }
        if let target = controller.pdfTarget, view.shownTarget != target.id {
            view.shownTarget = target.id
            view.reveal(page: target.page, rect: target.rect)
        }
    }
}

final class SyncPDFView: PDFView {
    var revision = -1
    var shownTarget: UUID?
    var onSync: ((Int, CGPoint) -> Void)?
    private var flash: PDFAnnotation?

    /// Swaps in a new PDF at the same page and offset, so a recompile doesn't lose your place.
    func replace(with pdf: PDFDocument) {
        let destination = currentDestination
        let pageIndex = destination?.page.flatMap { document?.index(for: $0) } ?? 0
        let point = destination?.point ?? .zero
        let scale = scaleFactor
        let wasAuto = autoScales || document == nil
        document = pdf
        if !wasAuto {
            autoScales = false
            scaleFactor = scale
        }
        if let page = pdf.page(at: min(pageIndex, max(0, pdf.pageCount - 1))), document != nil, pageIndex > 0 || point.y > 0 {
            go(to: PDFDestination(page: page, at: point))
        }
    }

    /// Scrolls to a SyncTeX box (top-left page coordinates) and marks it for a moment.
    func reveal(page index: Int, rect: CGRect) {
        guard let page = document?.page(at: index) else { return }
        let bounds = page.bounds(for: .mediaBox)
        let pdfRect = CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height).insetBy(dx: -2, dy: -2)
        go(to: pdfRect.insetBy(dx: 0, dy: -120), on: page)
        if let flash { flash.page?.removeAnnotation(flash) }
        let mark = PDFAnnotation(bounds: pdfRect, forType: .highlight, withProperties: nil)
        mark.color = NSColor(srgbRed: 0x04 / 255, green: 0x85 / 255, blue: 0xF7 / 255, alpha: 0.28)
        page.addAnnotation(mark)
        flash = mark
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self, weak mark, weak page] in
            guard let mark, let page else { return }
            page.removeAnnotation(mark)
            if self?.flash === mark { self?.flash = nil }
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 || event.modifierFlags.contains(.command) {
            let point = convert(event.locationInWindow, from: nil)
            if let page = page(for: point, nearest: true), let index = document?.index(for: page) {
                let p = convert(point, to: page)
                let height = page.bounds(for: .mediaBox).height
                onSync?(index, CGPoint(x: p.x, y: height - p.y))
                return
            }
        }
        super.mouseDown(with: event)
    }
}
