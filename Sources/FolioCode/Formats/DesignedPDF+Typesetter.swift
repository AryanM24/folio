import AppKit
import FolioKit

/// Paginates a styled attributed string with TextKit 1 (one container per page) and draws the
/// pages, running header, page numbers, cover and link annotations into a PDF context.
nonisolated struct Typesetter {
    let style: Style
    let paper: DesignedPDF.Paper
    let options: DesignedPDF.Options
    let text: NSAttributedString

    private var size: CGSize { paper.size }
    private var content: CGSize {
        CGSize(width: size.width - 2 * style.margins.side, height: size.height - style.margins.top - style.margins.bottom)
    }

    func pdf(warnings: [String]) throws -> DesignedPDF.Output {
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var containers: [NSTextContainer] = []

        func paginate() {
            while containers.count < 5000 {
                if let last = containers.last, NSMaxRange(layout.glyphRange(for: last)) >= layout.numberOfGlyphs { break }
                let container = NSTextContainer(size: content)
                container.lineFragmentPadding = 0
                layout.addTextContainer(container)
                containers.append(container)
            }
            while containers.count > 1, let last = containers.last, layout.glyphRange(for: last).length == 0 {
                layout.removeTextContainer(at: containers.count - 1)
                containers.removeLast()
            }
        }

        // Headings never end a page: push any that would to the next page with a form feed
        // (a container break), one at a time, re-paginating after each.
        for _ in 0..<500 {
            paginate()
            guard let (orphan, isTable) = orphanedHeading(storage, layout) else { break }
            if isTable {
                // A form feed can't sit inside a table cell, so it gets a hairline paragraph of its own.
                let p = NSMutableParagraphStyle()
                p.maximumLineHeight = 0.01
                storage.insert(
                    NSAttributedString(string: "\u{0C}\n", attributes: [.font: NSFont.systemFont(ofSize: 1), .paragraphStyle: p]),
                    at: orphan)
            } else {
                storage.insert(
                    NSAttributedString(string: "\u{0C}", attributes: storage.attributes(at: orphan, effectiveRange: nil)), at: orphan)
            }
        }

        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        var info: [CFString: Any] = [kCGPDFContextCreator: "Folio"]
        if let title = options.title { info[kCGPDFContextTitle] = title }
        if let author = options.author { info[kCGPDFContextAuthor] = author }
        if let subtitle = options.subtitle { info[kCGPDFContextSubject] = subtitle }
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary)
        else { throw FolioError("Folio couldn’t create the PDF.") }

        let graphics = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        defer { NSGraphicsContext.restoreGraphicsState() }

        func page(_ draw: () -> Void) {
            context.beginPDFPage(nil)
            context.saveGState()
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            draw()
            context.restoreGState()
        }

        let hasCover = options.cover == true && !(options.title ?? "").isEmpty
        if hasCover {
            page { drawCover() }
            context.endPDFPage()
        }
        let origin = CGPoint(x: style.margins.side, y: style.margins.top)
        for (index, container) in containers.enumerated() {
            let range = layout.glyphRange(for: container)
            page {
                layout.drawBackground(forGlyphRange: range, at: origin)
                layout.drawGlyphs(forGlyphRange: range, at: origin)
                drawFurniture(page: index + 1, of: containers.count)
            }
            addLinks(in: range, container: container, storage: storage, layout: layout, context: context)
            context.endPDFPage()
        }
        context.closePDF()
        return DesignedPDF.Output(
            data: data as Data, pages: containers.count + (hasCover ? 1 : 0), title: options.title, warnings: warnings)
    }

    /// The character index of the first heading whose page ends before its next paragraph's
    /// second line, unless the heading already starts a page.
    private func orphanedHeading(_ storage: NSTextStorage, _ layout: NSLayoutManager) -> (Int, Bool)? {
        let string = storage.string as NSString
        var found: (Int, Bool)?
        storage.enumerateAttribute(.keepWithNext, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard value != nil else { return }
            let heading = string.paragraphRange(for: range)
            let next = NSMaxRange(heading)
            guard next < storage.length else { return }
            let headingGlyph = layout.glyphIndexForCharacter(at: heading.location)
            let lastHeadingGlyph = layout.glyphIndexForCharacter(at: max(heading.location, next - 1))
            var line = NSRange()
            let headingRect = layout.lineFragmentRect(forGlyphAt: headingGlyph, effectiveRange: nil)
            guard headingRect.minY > 1 else { return }  // already at the top of a page
            let following = layout.glyphRange(
                forCharacterRange: string.paragraphRange(for: NSRange(location: next, length: 0)), actualCharacterRange: nil)
            let firstNext = layout.glyphIndexForCharacter(at: next)
            layout.lineFragmentRect(forGlyphAt: firstNext, effectiveRange: &line)
            let probe = NSMaxRange(line) < NSMaxRange(following) ? NSMaxRange(line) : firstNext
            let a = layout.textContainer(forGlyphAt: lastHeadingGlyph, effectiveRange: nil)
            let b = layout.textContainer(forGlyphAt: probe, effectiveRange: nil)
            if let a, let b, a !== b {
                found = (heading.location, value is NSTextTable)
                stop.pointee = true
            }
        }
        return found
    }

    // MARK: Page furniture

    private func draw(_ string: String, font: NSFont, color: NSColor, at y: CGFloat, alignment: NSTextAlignment) {
        let p = NSMutableParagraphStyle()
        p.alignment = alignment
        p.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
        text.draw(in: CGRect(x: style.margins.side, y: y, width: content.width, height: font.pointSize * 1.6))
    }

    private func drawFurniture(page: Int, of total: Int) {
        let small = Style.tabular(style.heading(7.8, weight: .regular))
        let footerY = size.height - style.margins.bottom * 0.62
        if style.runningHeader, page > 1, let title = options.title {
            draw(title, font: small, color: style.muted, at: style.margins.top * 0.5, alignment: .left)
        }
        switch style.theme {
        case .report, .memo:
            if total > 1 { draw("\(page) of \(total)", font: small, color: style.muted, at: footerY, alignment: .right) }
        case .invoice:
            if total > 1 { draw("Page \(page) of \(total)", font: small, color: style.muted, at: footerY, alignment: .right) }
        case .letter, .resume:
            if total > 1, page > 1 || style.numberFirstPage {
                draw("\(page)", font: small, color: style.muted, at: footerY, alignment: .center)
            }
        }
    }

    private func drawCover() {
        let width = content.width
        let x = style.margins.side
        var y = size.height * 0.34
        let accent = NSBezierPath(rect: CGRect(x: x, y: y, width: 40, height: 2.5))
        style.accent.setFill()
        accent.fill()
        y += 26
        func block(_ string: String, _ font: NSFont, _ color: NSColor, leading: CGFloat, kern: CGFloat = 0) -> CGFloat {
            let p = NSMutableParagraphStyle()
            p.minimumLineHeight = font.pointSize * leading
            p.maximumLineHeight = font.pointSize * leading
            let text = NSAttributedString(
                string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p, .kern: kern * font.pointSize])
            let height = ceil(text.boundingRect(with: CGSize(width: width, height: 1000), options: [.usesLineFragmentOrigin]).height)
            text.draw(with: CGRect(x: x, y: y, width: width, height: height), options: [.usesLineFragmentOrigin])
            return height
        }
        y += block(options.title ?? "", style.heading(34, weight: .semibold), style.ink, leading: 1.1, kern: -0.018)
        if let subtitle = options.subtitle {
            y += 12
            y += block(subtitle, style.heading(15, weight: .regular), style.muted, leading: 1.35)
        }
        let meta = [options.author, options.date].compactMap { $0 }
        if !meta.isEmpty {
            y = size.height - style.margins.bottom - 40
            for (index, line) in meta.enumerated() {
                y += block(
                    line, style.heading(10.5, weight: index == 0 ? .medium : .regular), index == 0 ? style.ink : style.muted, leading: 1.5)
            }
        }
    }

    /// Clickable areas for external links. PDF space is unflipped, so the rects are mirrored.
    private func addLinks(
        in glyphs: NSRange, container: NSTextContainer, storage: NSTextStorage, layout: NSLayoutManager, context: CGContext
    ) {
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(.link, in: characters) { value, range, _ in
            guard let url = value as? URL, let scheme = url.scheme, ["http", "https", "mailto"].contains(scheme) else { return }
            let glyphRange = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layout.enumerateEnclosingRects(
                forGlyphRange: glyphRange, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
            ) { rect, _ in
                let pdfRect = CGRect(
                    x: style.margins.side + rect.minX, y: size.height - style.margins.top - rect.maxY, width: rect.width,
                    height: rect.height)
                context.setURL(url as CFURL, for: pdfRect)
            }
        }
    }
}
