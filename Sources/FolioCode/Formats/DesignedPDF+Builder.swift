import AppKit
import FolioKit

extension NSAttributedString.Key {
    /// Marks headings so the typesetter can keep each with the text that follows it.
    nonisolated static let keepWithNext = NSAttributedString.Key("FolioKeepWithNext")
}

/// Markdown (Foundation's GFM parser) to one attributed string styled by a ``Style``.
nonisolated struct Builder {
    let style: Style
    var options: DesignedPDF.Options
    let fields: [(String, String)]
    let paper: DesignedPDF.Paper
    var warnings: [String] = []

    private let out = NSMutableAttributedString()
    private var table: PendingTable?
    /// The last list paragraph's range and outermost list, to open up the space after a list.
    private var lastList: (range: NSRange, list: Int)?
    private var markedItems: Set<Int> = []
    private var quoteBlocks: [Int: NSTextBlock] = [:]
    private var spaceBeforeNext: CGFloat = 0

    init(style: Style, options: DesignedPDF.Options, fields: [(String, String)], paper: DesignedPDF.Paper) {
        self.style = style
        self.options = options
        self.fields = fields
        self.paper = paper
    }

    var measure: CGFloat { paper.size.width - 2 * style.margins.side }
    var pageHeight: CGFloat { paper.size.height - style.margins.top - style.margins.bottom }

    // MARK: Blocks

    struct Piece {
        var text: String
        var inline: InlinePresentationIntent
        var link: URL?
        var image: URL?
    }

    struct Block {
        var intent: PresentationIntent?
        var pieces: [Piece]
        var plain: String { pieces.map(\.text).joined() }
    }

    mutating func build(_ markdown: String) throws -> NSAttributedString {
        let parsed: AttributedString
        do {
            parsed = try AttributedString(
                markdown: markdown,
                options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible),
                baseURL: options.baseURL)
        } catch {
            throw FolioError("Folio couldn’t read this Markdown.")
        }
        var blocks: [Block] = []
        for run in parsed.runs {
            let piece = Piece(
                text: String(parsed[run.range].characters), inline: run.inlinePresentationIntent ?? [], link: run.link,
                image: run.imageURL)
            if let last = blocks.last, last.intent == run.presentationIntent {
                blocks[blocks.count - 1].pieces.append(piece)
            } else {
                blocks.append(Block(intent: run.presentationIntent, pieces: [piece]))
            }
        }
        // A leading “# Title” becomes the title block, unless the caller named one. Letters keep theirs.
        if options.title == nil, style.theme != .letter, let first = blocks.first,
            case .header(level: 1) = first.intent?.components.first?.kind
        {
            options.title = first.plain.trimmingCharacters(in: .whitespaces)
            blocks.removeFirst()
        }
        if options.cover != true { titleBlock() }
        for block in blocks { emit(block) }
        flushTable()
        return out
    }

    private mutating func emit(_ block: Block) {
        let kinds = block.intent?.components.map(\.kind) ?? []
        if let cell = block.intent?.components.first(where: { if case .tableCell = $0.kind { true } else { false } }) {
            addCell(block, cell: cell)
            return
        }
        flushTable()
        let listIDs = block.intent?.components.filter { $0.kind == .unorderedList || $0.isOrderedList }.map(\.identity) ?? []
        if let last = lastList, listIDs.last != last.list {
            restyle(last.range) { $0.paragraphSpacing = style.bodySize * 0.85 }
            lastList = nil
        }
        switch kinds.first {
        case .header(let level)?:
            heading(block, level: level)
        case .codeBlock(let hint)?:
            code(block.plain, language: hint)
        case .thematicBreak?:
            rule()
        default:
            paragraph(block, listIDs: listIDs)
        }
    }

    // MARK: Paragraphs

    private func paragraphStyle(
        lineHeight: CGFloat?, after: CGFloat, before: CGFloat = 0, alignment: NSTextAlignment = .natural, hyphenate: Bool = true
    ) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        if let lineHeight {
            p.minimumLineHeight = lineHeight
            p.maximumLineHeight = lineHeight
        }
        p.paragraphSpacing = after
        p.paragraphSpacingBefore = before
        p.alignment = alignment
        p.hyphenationFactor = hyphenate ? style.hyphenation : 0
        return p
    }

    /// Appends `text` as one paragraph with `para`, taking any space owed by the block before.
    private mutating func append(_ text: NSAttributedString, _ para: NSParagraphStyle) {
        let start = out.length
        out.append(text)
        out.append(
            NSAttributedString(string: "\n", attributes: text.length > 0 ? text.attributes(at: text.length - 1, effectiveRange: nil) : [:]))
        let range = NSRange(location: start, length: out.length - start)
        let p = (para.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        p.paragraphSpacingBefore = max(p.paragraphSpacingBefore, spaceBeforeNext)
        spaceBeforeNext = 0
        out.addAttribute(.paragraphStyle, value: p, range: range)
    }

    private func restyle(_ range: NSRange, _ change: (NSMutableParagraphStyle) -> Void) {
        guard NSMaxRange(range) <= out.length,
            let p = (out.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy()
                as? NSMutableParagraphStyle
        else { return }
        change(p)
        out.addAttribute(.paragraphStyle, value: p, range: range)
    }

    private mutating func heading(_ block: Block, level: Int) {
        let size = style.headings[min(max(level, 1), 4) - 1]
        let weight: NSFont.Weight = level >= 4 ? .bold : .semibold
        let font = style.heading(size, weight: weight)
        let text = inline(block.pieces, font: font, color: level >= 4 ? style.muted : style.ink)
        if level <= 2 { text.addAttribute(.kern, value: -0.012 * size, range: NSRange(location: 0, length: text.length)) }
        text.addAttribute(.keepWithNext, value: true, range: NSRange(location: 0, length: text.length))
        let before: CGFloat =
            out.length == 0 ? 0 : (level == 1 ? style.bodySize * 2.2 : level == 2 ? style.bodySize * 1.7 : style.bodySize * 1.2)
        let p = paragraphStyle(lineHeight: size * 1.2, after: size * (level <= 2 ? 0.45 : 0.3), before: before, hyphenate: false)
        if level == 2, style.ruleUnderH2 {
            let block = fullWidthBlock()
            block.setWidth(0.6, type: .absoluteValueType, for: .border, edge: .maxY)
            block.setBorderColor(style.rule, for: .maxY)
            block.setWidth(3, type: .absoluteValueType, for: .padding, edge: .maxY)
            p.textBlocks = [block]
            p.paragraphSpacing = style.bodySize * 0.55
        }
        append(text, p)
    }

    private mutating func paragraph(_ block: Block, listIDs: [Int]) {
        let components = block.intent?.components ?? []
        let font = style.body()
        var color = style.ink
        var textBlocks: [NSTextBlock] = []
        // Block quotes: one text block per quote, so its paragraphs share one left rule.
        if let quote = components.first(where: { $0.kind == .blockQuote }) {
            let qb = quoteBlocks[quote.identity] ?? quoteBlock()
            quoteBlocks[quote.identity] = qb
            textBlocks = [qb]
            color = style.ink.withAlphaComponent(0.78)
        }
        // A paragraph that is only an image is a figure: centred, with its alt text as the caption.
        if block.pieces.count == 1, let url = block.pieces[0].image {
            figure(url, caption: block.plain)
            return
        }
        let text = inline(block.pieces, font: font, color: color)
        let p = paragraphStyle(lineHeight: style.bodySize * style.leading, after: style.bodySize * 0.85)
        p.textBlocks = textBlocks
        if let item = components.first(where: { if case .listItem = $0.kind { true } else { false } }) {
            let depth = CGFloat(listIDs.count)
            let indent = style.bodySize * 1.75 * depth
            p.headIndent = indent
            p.firstLineHeadIndent = indent
            p.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            p.paragraphSpacing = style.bodySize * 0.3
            if !markedItems.contains(item.identity) {
                markedItems.insert(item.identity)
                var marker = "•"
                if case .listItem(let ordinal) = item.kind,
                    components.first(where: { $0.isOrderedList || $0.kind == .unorderedList })?.isOrderedList == true
                {
                    marker = "\(ordinal)."
                }
                // GitHub task lists arrive as literal “[ ] ” and “[x] ”.
                let raw = text.string
                if raw.hasPrefix("[ ] ") || raw.hasPrefix("[x] ") || raw.hasPrefix("[X] ") {
                    marker = raw.hasPrefix("[ ]") ? "☐" : "☑"
                    text.deleteCharacters(in: NSRange(location: 0, length: 4))
                }
                p.firstLineHeadIndent = indent - style.bodySize * 1.35
                let markerFont = marker.hasSuffix(".") ? Style.tabular(font) : font
                text.insert(
                    NSAttributedString(
                        string: marker + "\t", attributes: [.font: markerFont, .foregroundColor: marker == "•" ? style.muted : color]),
                    at: 0)
            }
            append(text, p)
            if let outer = listIDs.last { lastList = (NSRange(location: out.length - text.length - 1, length: text.length + 1), outer) }
            return
        }
        append(text, p)
    }

    /// TextKit 1 only lays a plain text block out as a block once it has a width.
    private func fullWidthBlock() -> NSTextBlock {
        let block = NSTextBlock()
        block.setValue(100, type: .percentageValueType, for: .width)
        return block
    }

    private func quoteBlock() -> NSTextBlock {
        let block = fullWidthBlock()
        block.setWidth(1.6, type: .absoluteValueType, for: .border, edge: .minX)
        block.setBorderColor(style.theme == .report ? style.accent.withAlphaComponent(0.55) : style.rule, for: .minX)
        block.setWidth(style.bodySize * 1.2, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(1, type: .absoluteValueType, for: .padding, edge: .minY)
        block.setWidth(1, type: .absoluteValueType, for: .padding, edge: .maxY)
        return block
    }

    private mutating func code(_ source: String, language: String?) {
        var source = source
        if source.hasSuffix("\n") { source.removeLast() }
        let lang = language.flatMap { Language(fenceName: $0.split(separator: " ").first.map(String.init) ?? $0) } ?? .plain
        let text = NSMutableAttributedString(attributedString: PrintSupport.coloredSource(source, language: lang, fontSize: style.codeSize))
        // One paragraph, so the block keeps a single background; line separators keep the lines.
        text.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", options: [], range: NSRange(location: 0, length: text.length))
        if lang == .plain { text.addAttribute(.foregroundColor, value: style.ink, range: NSRange(location: 0, length: text.length)) }
        let block = fullWidthBlock()
        block.backgroundColor = style.codeBackground
        block.setWidth(style.codeSize * 1.1, type: .absoluteValueType, for: .padding)
        block.setWidth(style.codeSize * 1.4, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(style.codeSize * 1.4, type: .absoluteValueType, for: .padding, edge: .maxX)
        let p = paragraphStyle(lineHeight: style.codeSize * 1.5, after: 0, before: style.bodySize * 0.15, hyphenate: false)
        p.lineBreakMode = .byCharWrapping
        p.textBlocks = [block]
        append(text, p)
        spaceBeforeNext = style.bodySize * 1.1
    }

    private mutating func rule() {
        let block = fullWidthBlock()
        block.setWidth(0.6, type: .absoluteValueType, for: .border, edge: .maxY)
        block.setBorderColor(style.rule, for: .maxY)
        let p = paragraphStyle(lineHeight: 2, after: style.bodySize * 1.3, before: style.bodySize * 0.4)
        p.textBlocks = [block]
        append(NSAttributedString(string: " ", attributes: [.font: style.body(2)]), p)
    }

    private mutating func figure(_ url: URL, caption: String) {
        let p = paragraphStyle(lineHeight: nil, after: style.bodySize * 0.5, before: style.bodySize * 0.4, alignment: .center)
        guard let attachment = image(url, alt: caption) else {
            append(
                NSAttributedString(string: "[\(caption)]", attributes: [.font: style.body(italic: true), .foregroundColor: style.muted]), p)
            return
        }
        append(attachment, p)
        let trimmed = caption.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            let font = style.body(style.bodySize * 0.86, italic: true)
            append(
                NSAttributedString(string: smart(trimmed), attributes: [.font: font, .foregroundColor: style.muted]),
                paragraphStyle(lineHeight: font.pointSize * 1.4, after: style.bodySize * 1.1, alignment: .center))
        } else {
            restyle(NSRange(location: out.length - 2, length: 2)) { $0.paragraphSpacing = style.bodySize * 1.1 }
        }
    }

    /// A local image scaled to fit the column and at most 55 % of the page, at 144 dpi when it fits.
    private mutating func image(_ url: URL, alt: String) -> NSAttributedString? {
        let resolved = url.absoluteURL
        guard resolved.isFileURL else {
            warnings.append("Skipped the remote image \(url.absoluteString): Folio never fetches from the network.")
            return nil
        }
        guard options.allowImage(resolved) else {
            warnings.append("Skipped \(resolved.path): it's outside the allowed folders.")
            return nil
        }
        guard let image = NSImage(contentsOf: resolved), let rep = image.representations.first else {
            warnings.append("Skipped \(resolved.path): it isn't an image Folio can read.")
            return nil
        }
        var size = CGSize(width: CGFloat(max(rep.pixelsWide, 1)) / 2, height: CGFloat(max(rep.pixelsHigh, 1)) / 2)
        if rep.pixelsWide <= 0 { size = image.size }
        let scale = min(1, measure / size.width, pageHeight * 0.55 / size.height)
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: 0, width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(.toolTip, value: alt, range: NSRange(location: 0, length: result.length))
        return result
    }

    // MARK: Title block

    private mutating func titleBlock() {
        guard let title = options.title, !title.isEmpty else {
            if !fields.isEmpty, style.theme == .memo || style.theme == .invoice { detailsGrid(fields) }
            return
        }
        let titleSize: CGFloat =
            switch style.theme {
            case .report: 26
            case .memo: 19
            case .letter: 16
            case .resume: style.headings[0]
            case .invoice: 27
            }
        let titleFont = style.heading(titleSize, weight: style.theme == .resume ? .bold : .semibold)
        let t = NSMutableAttributedString(
            string: smart(title), attributes: [.font: titleFont, .foregroundColor: style.ink, .kern: -0.015 * titleSize])
        append(t, paragraphStyle(lineHeight: titleSize * 1.12, after: titleSize * 0.22, hyphenate: false))
        if let subtitle = options.subtitle {
            let size = style.theme == .resume ? style.bodySize : titleSize * 0.5
            let font = style.theme == .resume ? style.body(size) : style.heading(size, weight: .regular)
            append(
                NSAttributedString(string: smart(subtitle), attributes: [.font: font, .foregroundColor: style.muted]),
                paragraphStyle(lineHeight: size * 1.35, after: style.bodySize * 0.4, hyphenate: false))
        }
        switch style.theme {
        case .memo, .invoice:
            var rows = fields
            if let author = options.author, !rows.contains(where: { $0.0 == "from" }) { rows.insert(("from", author), at: 0) }
            if let date = options.date, !rows.contains(where: { $0.0 == "date" }) {
                let after = rows.lastIndex { ["to", "from", "cc", "number"].contains($0.0) } ?? -1
                rows.insert(("date", date), at: after + 1)
            }
            spaceBeforeNext = style.bodySize * 0.6
            detailsGrid(rows)
        default:
            let byline = [options.author, options.date].compactMap { $0 }.joined(separator: "  ·  ")
            if !byline.isEmpty, style.theme != .resume {
                let font = style.heading(style.bodySize * 0.88, weight: .regular)
                append(
                    NSAttributedString(string: smart(byline), attributes: [.font: font, .foregroundColor: style.muted]),
                    paragraphStyle(lineHeight: font.pointSize * 1.4, after: 0, before: style.bodySize * 0.3))
            }
        }
        rule()
        restyle(NSRange(location: out.length - 2, length: 2)) {
            $0.paragraphSpacing = style.bodySize * (style.theme == .resume ? 0.9 : 1.6)
            $0.paragraphSpacingBefore = style.bodySize * 0.5
        }
    }

    /// Space owed before a table can't go inside its first cell, so it gets a line of its own.
    private mutating func spaceBeforeTable() {
        guard spaceBeforeNext > 0 else { return }
        append(NSAttributedString(string: " ", attributes: [.font: style.body(1)]), paragraphStyle(lineHeight: 0.01, after: 0))
    }

    /// Label / value rows without rules (memo To/From, invoice number and due date).
    private mutating func detailsGrid(_ rows: [(String, String)]) {
        spaceBeforeTable()
        let table = NSTextTable()
        table.numberOfColumns = 2
        table.collapsesBorders = true
        let labelFont = style.heading(style.bodySize * 0.92, weight: .medium)
        let valueFont = Style.tabular(style.theme == .resume ? style.body() : Style.font(.system, style.bodySize))
        for (row, (key, value)) in rows.enumerated() {
            for column in 0..<2 {
                let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setWidth(2.5, type: .absoluteValueType, for: .padding, edge: .minY)
                cell.setWidth(2.5, type: .absoluteValueType, for: .padding, edge: .maxY)
                if column == 0 {
                    cell.setValue(style.bodySize * 7, type: .absoluteValueType, for: .width)
                }
                let p = paragraphStyle(lineHeight: style.bodySize * 1.35, after: 0, hyphenate: false)
                p.textBlocks = [cell]
                let text =
                    column == 0
                    ? NSAttributedString(
                        string: key.prefix(1).uppercased() + key.dropFirst(), attributes: [.font: labelFont, .foregroundColor: style.muted])
                    : NSAttributedString(string: smart(value), attributes: [.font: valueFont, .foregroundColor: style.ink])
                append(text, p)
            }
        }
    }

    // MARK: Tables

    struct PendingTable {
        var id: Int
        var columns: [PresentationIntent.TableColumn]
        var rowIDs: [Int] = []
        var headerRows: Set<Int> = []
        var cells: [Int: [Int: NSAttributedString]] = [:]
        var plain: [Int: [Int: String]] = [:]
    }

    private mutating func addCell(_ block: Block, cell: PresentationIntent.IntentType) {
        guard case .tableCell(let column) = cell.kind,
            let tableIntent = block.intent?.components.first(where: { if case .table = $0.kind { true } else { false } }),
            case .table(let columns) = tableIntent.kind,
            let row = block.intent?.components.first(where: {
                $0.kind == .tableHeaderRow || { if case .tableRow = $0.kind { true } else { false } }($0)
            })
        else { return }
        if table?.id != tableIntent.identity {
            flushTable()
            table = PendingTable(id: tableIntent.identity, columns: columns)
        }
        let rowIndex: Int
        if let index = table?.rowIDs.firstIndex(of: row.identity) {
            rowIndex = index
        } else {
            table?.rowIDs.append(row.identity)
            rowIndex = (table?.rowIDs.count ?? 1) - 1
        }
        if row.kind == .tableHeaderRow { table?.headerRows.insert(rowIndex) }
        let header = row.kind == .tableHeaderRow
        let size = style.bodySize * (style.theme == .resume ? 1 : 0.92)
        let family: Style.Family = style.bodyFamily == .charter ? .system : style.bodyFamily
        let font = Style.tabular(header ? Style.font(family, size * 0.95, weight: .semibold) : Style.font(family, size))
        let cellText = inline(block.pieces, font: font, color: style.ink)
        table?.cells[rowIndex, default: [:]][column] = cellText
        table?.plain[rowIndex, default: [:]][column] = block.plain
    }

    private static func isNumeric(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.contains(where: \.isNumber) else { return false }
        return t.allSatisfy { $0.isNumber || " .,%$€£¥+-−–()×x".contains($0) }
    }

    private mutating func flushTable() {
        guard let pending = table else { return }
        table = nil
        let count = max(pending.columns.count, (pending.cells.values.flatMap(\.keys).max() ?? 0) + 1)
        let rows = pending.rowIDs.count
        let nsTable = NSTextTable()
        nsTable.numberOfColumns = count
        nsTable.collapsesBorders = false
        nsTable.hidesEmptyCells = false
        nsTable.setValue(100, type: .percentageValueType, for: .width)
        // Numbers align right when the Markdown didn't ask otherwise.
        let numeric = (0..<count).map { column in
            let body = (0..<rows).filter { !pending.headerRows.contains($0) }.compactMap { pending.plain[$0]?[column] }.filter {
                !$0.trimmingCharacters(in: .whitespaces).isEmpty
            }
            return !body.isEmpty && body.allSatisfy(Self.isNumeric)
        }
        let heavy = style.ink.withAlphaComponent(0.85)
        spaceBeforeTable()
        // Columns get widths in proportion to their longest text, so prose columns don't wrap
        // while short ones sit wide.
        let weights = (0..<count).map { column in
            CGFloat(min(max((0..<rows).compactMap { pending.plain[$0]?[column]?.count }.max() ?? 1, 4), 48))
        }
        let totalWeight = weights.reduce(0, +)
        for row in 0..<rows {
            let header = pending.headerRows.contains(row)
            for column in 0..<count {
                let cell = NSTextTableBlock(table: nsTable, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setValue(100 * weights[column] / totalWeight, type: .percentageValueType, for: .width)
                let vertical = style.bodySize * (style.theme == .resume ? 0.25 : 0.42)
                cell.setWidth(vertical, type: .absoluteValueType, for: .padding, edge: .minY)
                cell.setWidth(vertical, type: .absoluteValueType, for: .padding, edge: .maxY)
                cell.setWidth(column == 0 ? 0 : style.bodySize * 0.7, type: .absoluteValueType, for: .padding, edge: .minX)
                cell.setWidth(column == count - 1 ? 0 : style.bodySize * 0.7, type: .absoluteValueType, for: .padding, edge: .maxX)
                if header {
                    if row == 0 {
                        cell.setWidth(0.9, type: .absoluteValueType, for: .border, edge: .minY)
                        cell.setBorderColor(heavy, for: .minY)
                    }
                    cell.setWidth(0.6, type: .absoluteValueType, for: .border, edge: .maxY)
                    cell.setBorderColor(heavy, for: .maxY)
                } else {
                    let last = row == rows - 1
                    cell.setWidth(last ? 0.9 : 0.4, type: .absoluteValueType, for: .border, edge: .maxY)
                    cell.setBorderColor(last ? heavy : style.rule, for: .maxY)
                }
                var alignment: NSTextAlignment = .natural
                if column < pending.columns.count {
                    switch pending.columns[column].alignment {
                    case .center: alignment = .center
                    case .right: alignment = .right
                    default: alignment = numeric[column] ? .right : .natural
                    }
                }
                let content =
                    pending.cells[row]?[column] ?? NSAttributedString(string: "", attributes: [.font: style.body(style.bodySize * 0.92)])
                let font = (content.length > 0 ? content.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil) ?? style.body()
                let p = paragraphStyle(lineHeight: font.pointSize * 1.32, after: 0, alignment: alignment, hyphenate: false)
                p.textBlocks = [cell]
                append(content, p)
                // The header row stays with the first body row; the value says to move the whole table.
                if header {
                    out.addAttribute(
                        .keepWithNext, value: nsTable, range: NSRange(location: out.length - content.length - 1, length: content.length + 1)
                    )
                }
            }
        }
        spaceBeforeNext = style.bodySize * 1.2
    }

    // MARK: Inline

    private func inline(_ pieces: [Piece], font: NSFont, color: NSColor) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        var previous: Character = " "
        for piece in pieces {
            var text = piece.text
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let traits = piece.inline
            if traits.contains(.code) {
                attributes[.font] = style.mono(font.pointSize * 0.86)
                attributes[.backgroundColor] = style.codeBackground
            } else {
                let bold = traits.contains(.stronglyEmphasized) || font.fontDescriptor.symbolicTraits.contains(.bold)
                let italic = traits.contains(.emphasized)
                if bold || italic {
                    attributes[.font] =
                        font.fontName.hasPrefix(".") || font.familyName == nil
                        ? Style.font(.system, font.pointSize, weight: bold ? .semibold : .regular, italic: italic)
                        : restyled(font, bold: bold, italic: italic)
                }
                text = smart(text, after: previous)
            }
            if traits.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if traits.contains(.softBreak) { text = style.theme == .letter ? "\u{2028}" : " " }
            if traits.contains(.lineBreak) { text = "\u{2028}" }
            if let link = piece.link {
                attributes[.link] = link
                attributes[.foregroundColor] = style.accent
            }
            if let last = text.last { previous = last }
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        return result
    }

    /// The same family in bold and/or italic, falling back to the theme's body face.
    private func restyled(_ font: NSFont, bold: Bool, italic: Bool) -> NSFont {
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        if let family = font.familyName {
            let descriptor = NSFontDescriptor(fontAttributes: [.family: family]).withSymbolicTraits(traits)
            if let found = NSFont(descriptor: descriptor, size: font.pointSize), found.familyName == family { return found }
        }
        return style.body(font.pointSize, bold: bold, italic: italic)
    }

    // MARK: Punctuation

    /// Curly quotes, en and em dashes and an ellipsis, as a typesetter would set them.
    func smart(_ text: String, after previous: Character = " ") -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var prev = previous
        var chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            let opening = prev.isWhitespace || "([{—–-/\u{2028}".contains(prev)
            switch c {
            case "\"": out.append(opening ? "“" : "”")
            case "'": out.append(opening ? "‘" : "’")
            case "-" where i + 2 < chars.count && chars[i + 1] == "-" && chars[i + 2] == "-":
                out.append("—")
                i += 2
            case "-" where i + 1 < chars.count && chars[i + 1] == "-":
                out.append("—")
                i += 1
            case "-" where prev == " " && i + 1 < chars.count && chars[i + 1] == " ":
                out.append("–")
            case "." where i + 2 < chars.count && chars[i + 1] == "." && chars[i + 2] == ".":
                out.append("…")
                i += 2
            default: out.append(c)
            }
            prev = out.last ?? c
            i += 1
        }
        chars.removeAll()
        return out
    }
}

extension PresentationIntent.IntentType {
    nonisolated var isOrderedList: Bool { kind == .orderedList }
}
