import AppKit
import FolioKit
import PDFKit

/// Compares two PDFs: the words (per-page text diffed with `CollectionDifference`) and
/// the pixels (each page pair rendered and differenced, for drawings and scans).
nonisolated enum PDFComparer {
    struct TextChange: Encodable, Sendable, Hashable, Identifiable {
        enum Kind: String, Codable, Sendable { case removed, added }
        let kind: Kind
        /// 1-based, in the original for removals and in the revision for additions.
        let page: Int
        let text: String
        /// Word indices in that document, for highlighting.
        let words: Range<Int>
        var id: String { "\(kind.rawValue):\(words.lowerBound)" }

        enum CodingKeys: String, CodingKey { case kind, page, text }
    }

    struct PageChange: Encodable, Sendable, Hashable, Identifiable {
        /// 1-based, in the revision (in the original when `onlyIn` is "original").
        let page: Int
        /// 1-based page in the original it was compared with, which differs from `page` once
        /// pages were inserted or removed before it.
        var originalPage: Int? = nil
        /// Share of pixels that differ, 0…1.
        let changed: Double
        /// The area that changed, in the revision's page space: [x, y, width, height].
        let box: [Double]?
        /// "original" or "revision" when the page exists in only one of them.
        let onlyIn: String?
        var id: String { "\(onlyIn ?? "both"):\(page)" }

        enum CodingKeys: String, CodingKey {
            case page, changed, box
            case originalPage = "original_page"
            case onlyIn = "only_in"
        }
    }

    struct Result: Encodable, Sendable {
        let originalPages: Int
        let revisionPages: Int
        let identical: Bool
        let text: [TextChange]
        let pages: [PageChange]
        let truncated: Bool

        enum CodingKeys: String, CodingKey {
            case identical, text, pages, truncated
            case originalPages = "original_pages"
            case revisionPages = "revision_pages"
        }

        var json: String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
    }

    struct Word {
        let text: String
        /// 0-based page index.
        let page: Int
        /// In `PDFPage.string`.
        let range: NSRange
    }

    /// More changes than this are cut off (and `truncated` is set): past it, a list stops helping.
    static let maxChanges = 2000
    /// Rendering resolution for the pixel comparison: 1 pixel per point.
    static let scale: CGFloat = 1

    static func words(of document: PDFDocument) -> [Word] {
        var words: [Word] = []
        for index in 0..<document.pageCount {
            guard let text = document.page(at: index)?.string as NSString? else { continue }
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byWords) { word, range, _, _ in
                if let word { words.append(Word(text: word, page: index, range: range)) }
            }
        }
        return words
    }

    static func compare(_ original: PDFDocument, _ revision: PDFDocument) -> Result {
        let old = words(of: original), new = words(of: revision)
        let difference = new.map(\.text).difference(from: old.map(\.text))
        var changes: [TextChange] = []
        func runs(_ offsets: [Int]) -> [Range<Int>] {
            var result: [Range<Int>] = []
            for offset in offsets.sorted() {
                if let last = result.last, last.upperBound == offset {
                    result[result.count - 1] = last.lowerBound..<(offset + 1)
                } else {
                    result.append(offset..<(offset + 1))
                }
            }
            return result
        }
        let removed = difference.removals.map { if case .remove(let offset, _, _) = $0 { offset } else { -1 } }
        let inserted = difference.insertions.map { if case .insert(let offset, _, _) = $0 { offset } else { -1 } }
        for run in runs(removed) {
            changes.append(
                TextChange(
                    kind: .removed, page: old[run.lowerBound].page + 1, text: old[run].map(\.text).joined(separator: " "), words: run))
        }
        for run in runs(inserted) {
            changes.append(
                TextChange(kind: .added, page: new[run.lowerBound].page + 1, text: new[run].map(\.text).joined(separator: " "), words: run))
        }
        changes.sort {
            ($0.page, $0.kind == .added ? 1 : 0, $0.words.lowerBound) < ($1.page, $1.kind == .added ? 1 : 0, $1.words.lowerBound)
        }

        var pages: [PageChange] = []
        for pair in alignPages(pageWords(old, count: original.pageCount), pageWords(new, count: revision.pageCount)) {
            switch pair {
            case (let i?, nil):
                pages.append(PageChange(page: i + 1, originalPage: i + 1, changed: 1, box: nil, onlyIn: "original"))
            case (nil, let j?):
                pages.append(PageChange(page: j + 1, changed: 1, box: nil, onlyIn: "revision"))
            case (let i?, let j?):
                guard let a = original.page(at: i), let b = revision.page(at: j), let diff = visualDiff(a, b), diff.changed > 0
                else { continue }
                let box = diff.box.map { [$0.minX, $0.minY, $0.width, $0.height].map { (Double($0) * 10).rounded() / 10 } }
                pages.append(
                    PageChange(
                        page: j + 1, originalPage: i + 1, changed: (diff.changed * 10000).rounded() / 10000, box: box, onlyIn: nil))
            case (nil, nil): continue
            }
        }
        let truncated = changes.count > maxChanges
        return Result(
            originalPages: original.pageCount, revisionPages: revision.pageCount, identical: changes.isEmpty && pages.isEmpty,
            text: Array(changes.prefix(maxChanges)), pages: pages, truncated: truncated)
    }

    private static func pageWords(_ words: [Word], count: Int) -> [Set<String>] {
        var pages = [Set<String>](repeating: [], count: count)
        for word in words where word.page < count { pages[word.page].insert(word.text.lowercased()) }
        return pages
    }

    /// Pairs original and revision pages in order by how much text they share (Jaccard),
    /// keeping the pairing with the most similarity, so an inserted or removed page shows as
    /// such instead of making every later page look changed. Pages with no text (scans)
    /// pair with each other by position. Unpaired pages come back with `nil` on the other side.
    static func alignPages(_ original: [Set<String>], _ revision: [Set<String>]) -> [(Int?, Int?)] {
        let n = original.count, m = revision.count
        // shortcut: past 4M page pairs, pair by position; align in bands if huge diffs matter.
        guard n * m <= 4_000_000 else {
            return (0..<max(n, m)).map { ($0 < n ? $0 : nil, $0 < m ? $0 : nil) }
        }
        func similarity(_ i: Int, _ j: Int) -> Double {
            let a = original[i], b = revision[j]
            if a.isEmpty || b.isEmpty { return a.isEmpty && b.isEmpty ? 0.5 : 0 }
            let shared = a.intersection(b).count
            return Double(shared) / Double(a.count + b.count - shared)
        }
        // score[i][j]: the best total similarity pairing the first i original and j revision pages.
        var score = [Double](repeating: 0, count: (n + 1) * (m + 1))
        var sims = [Double](repeating: 0, count: n * m)
        for i in 0..<n {
            for j in 0..<m {
                let sim = similarity(i, j)
                sims[i * m + j] = sim
                let diagonal = sim > 0 ? score[i * (m + 1) + j] + sim : 0
                score[(i + 1) * (m + 1) + j + 1] = max(score[i * (m + 1) + j + 1], score[(i + 1) * (m + 1) + j], diagonal)
            }
        }
        var pairs: [(Int?, Int?)] = []
        var i = n, j = m
        while i > 0 || j > 0 {
            let here = score[i * (m + 1) + j]
            if i > 0, j > 0, sims[(i - 1) * m + j - 1] > 0, here == score[(i - 1) * (m + 1) + j - 1] + sims[(i - 1) * m + j - 1] {
                pairs.append((i - 1, j - 1))
                i -= 1
                j -= 1
            } else if i > 0, j == 0 || here == score[(i - 1) * (m + 1) + j] {
                pairs.append((i - 1, nil))
                i -= 1
            } else {
                pairs.append((nil, j - 1))
                j -= 1
            }
        }
        return pairs.reversed()
    }

    struct VisualDiff {
        let changed: Double
        /// Revision page space.
        let box: CGRect?
        /// The revision faded, with changed pixels in red.
        let image: CGImage?
    }

    /// Renders both pages at the revision's size and compares them pixel by pixel.
    /// Small differences (antialiasing) under a threshold don't count.
    static func visualDiff(_ original: PDFPage, _ revision: PDFPage, makeImage: Bool = false) -> VisualDiff? {
        let media = revision.bounds(for: .mediaBox)
        let width = Int((media.width * scale).rounded()), height = Int((media.height * scale).rounded())
        guard width > 0, height > 0, let a = pixels(original, width: width, height: height),
            let b = pixels(revision, width: width, height: height)
        else { return nil }
        var changed = 0
        var minX = width, minY = height, maxX = -1, maxY = -1
        var out = makeImage ? [UInt8](repeating: 255, count: width * height * 4) : []
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let delta = max(abs(Int(a[i]) - Int(b[i])), abs(Int(a[i + 1]) - Int(b[i + 1])), abs(Int(a[i + 2]) - Int(b[i + 2])))
                if delta > 48 {
                    changed += 1
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                    if makeImage { out[i] = 230; out[i + 1] = 40; out[i + 2] = 40 }
                } else if makeImage {
                    for c in 0..<3 { out[i + c] = UInt8(255 - (255 - Int(b[i + c])) * 3 / 10) }
                }
            }
        }
        let fraction = Double(changed) / Double(width * height)
        // Bitmap rows run top-down; page space is bottom-up.
        let box =
            changed > 0
            ? CGRect(
                x: media.minX + CGFloat(minX) / scale, y: media.minY + CGFloat(height - 1 - maxY) / scale,
                width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
            : nil
        var image: CGImage?
        if makeImage {
            image = out.withUnsafeMutableBytes { buffer in
                CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
            }
        }
        return VisualDiff(changed: fraction, box: box, image: image)
    }

    /// RGBA pixels of `page`'s media box stretched to `width`×`height`, top row first.
    private static func pixels(_ page: PDFPage, width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            let media = page.bounds(for: .mediaBox)
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: CGFloat(width) / media.width, y: CGFloat(height) / media.height)
            context.translateBy(x: -media.minX, y: -media.minY)
            if let ref = page.pageRef { context.drawPDFPage(ref) }
            for annotation in page.annotations where annotation.shouldDisplay {
                context.saveGState()
                annotation.draw(with: .mediaBox, in: context)
                context.restoreGState()
            }
            return true
        }
        return ok ? bytes : nil
    }

    /// A copy of `revision` marked up for review: added words highlighted, removed words
    /// in notes on the page where they were, and pages whose pixels changed outlined.
    static func changesDocument(original: PDFDocument, revision: PDFDocument, result: Result) -> PDFDocument {
        let copy = PDFOperations.extract(Array(0..<revision.pageCount), from: revision)
        let newWords = words(of: copy)
        for change in result.text {
            switch change.kind {
            case .added:
                for word in newWords[change.words] {
                    guard let page = copy.page(at: word.page), let selection = page.selection(for: word.range) else { continue }
                    for line in selection.selectionsByLine() {
                        let mark = PDFAnnotation(bounds: line.bounds(for: page), forType: .highlight, withProperties: nil)
                        mark.color = NSColor.systemGreen.withAlphaComponent(0.45)
                        mark.contents = "Added"
                        page.addAnnotation(mark)
                    }
                }
            case .removed:
                guard let page = copy.page(at: min(change.page, copy.pageCount) - 1) else { continue }
                let bounds = page.bounds(for: .cropBox)
                let note = PDFAnnotation(
                    bounds: CGRect(x: bounds.minX + 8, y: bounds.maxY - 28, width: 20, height: 20), forType: .text, withProperties: nil)
                note.contents = "Removed: \(change.text)"
                note.color = .systemRed
                page.addAnnotation(note)
            }
        }
        for change in result.pages {
            guard let box = change.box, box.count == 4, let page = copy.page(at: change.page - 1) else { continue }
            let rect = CGRect(x: box[0], y: box[1], width: box[2], height: box[3]).insetBy(dx: -4, dy: -4)
            let outline = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
            outline.color = .systemRed
            let border = PDFBorder()
            border.lineWidth = 1.5
            outline.border = border
            outline.contents = "Changed"
            page.addAnnotation(outline)
        }
        return copy
    }
}
