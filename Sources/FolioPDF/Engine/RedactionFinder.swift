import FolioKit
import PDFKit

/// Find-and-redact: sensitive text found by pattern, turned into boxes for ``Redactor``.
///
/// Matching runs over `PDFPage.string`: `NSDataDetector` for emails, links, phone numbers,
/// dates and addresses, regular expressions for the rest. Each match maps back to page
/// rectangles through `PDFPage.selection(for:)`, one per line it spans.
nonisolated enum RedactionFinder {
    enum Kind: String, CaseIterable, Codable, Sendable {
        case email, phone, date, address, link, ssn, card, custom

        var title: String {
            switch self {
            case .email: "Email addresses"
            case .phone: "Phone numbers"
            case .date: "Dates"
            case .address: "Street addresses"
            case .link: "Web links"
            case .ssn: "US Social Security numbers"
            case .card: "Card numbers"
            case .custom: "Pattern"
            }
        }

        /// Built-in regular expressions, for kinds `NSDataDetector` doesn't know.
        var expression: String? {
            switch self {
            case .ssn: #"\b\d{3}-\d{2}-\d{4}\b"#
            case .card: #"\b(?:\d[ -]?){12,18}\d\b"#
            default: nil
            }
        }
    }

    struct Match: Codable, Sendable, Hashable, Identifiable {
        /// 0-based page index.
        let page: Int
        let kind: Kind
        let text: String
        /// Where the text is in `PDFPage.string` (UTF-16).
        let location: Int
        let length: Int
        /// Page space, one per line of text.
        let rects: [CGRect]
        var id: String { "\(page):\(location):\(length)" }
    }

    /// "email, phone" → kinds. Unknown names are an error that lists the valid ones.
    static func kinds(_ list: String) throws -> Set<Kind> {
        var kinds = Set<Kind>()
        for name in list.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) where !name.isEmpty {
            guard let kind = Kind(rawValue: name), kind != .custom else {
                let valid = Kind.allCases.filter { $0 != .custom }.map(\.rawValue).joined(separator: ", ")
                throw FolioError("“\(name)” isn't a pattern Folio knows. Use any of: \(valid).")
            }
            kinds.insert(kind)
        }
        return kinds
    }

    /// Every match on every page, in reading order. Overlapping matches are all kept;
    /// redacting both covers the union.
    static func find(in document: PDFDocument, kinds: Set<Kind>, regex: String? = nil) throws -> [Match] {
        var expressions: [(Kind, NSRegularExpression)] = try kinds.compactMap { kind in
            try kind.expression.map { (kind, try NSRegularExpression(pattern: $0)) }
        }
        if let regex, !regex.isEmpty {
            do {
                expressions.append((.custom, try NSRegularExpression(pattern: regex, options: [.caseInsensitive])))
            } catch {
                throw FolioError("“\(regex)” isn't a valid regular expression.")
            }
        }
        var types: NSTextCheckingResult.CheckingType = []
        if kinds.contains(.email) || kinds.contains(.link) { types.insert(.link) }
        if kinds.contains(.phone) { types.insert(.phoneNumber) }
        if kinds.contains(.date) { types.insert(.date) }
        if kinds.contains(.address) { types.insert(.address) }
        let detector = types.isEmpty ? nil : try NSDataDetector(types: types.rawValue)
        guard detector != nil || !expressions.isEmpty else { throw FolioError("Choose at least one pattern to find.") }

        var matches: [Match] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index), let text = page.string, !text.isEmpty else { continue }
            let all = NSRange(location: 0, length: (text as NSString).length)
            var found: [(Kind, NSRange)] = []
            for result in detector?.matches(in: text, range: all) ?? [] {
                guard let kind = kind(of: result), kinds.contains(kind) else { continue }
                found.append((kind, result.range))
            }
            for (kind, expression) in expressions {
                for result in expression.matches(in: text, range: all) {
                    // A more specific pattern wins over the detector for the same text (an SSN isn't a phone number).
                    found.removeAll { $0.1 == result.range }
                    found.append((kind, result.range))
                }
            }
            for (kind, range) in found.sorted(by: { $0.1.location < $1.1.location }) where range.length > 0 {
                let rects = (page.selection(for: range)?.selectionsByLine() ?? [])
                    .map { $0.bounds(for: page).insetBy(dx: -1, dy: -1) }
                    .filter { !$0.isEmpty }
                guard !rects.isEmpty else { continue }
                matches.append(
                    Match(
                        page: index, kind: kind, text: (text as NSString).substring(with: range), location: range.location,
                        length: range.length, rects: rects))
            }
        }
        return matches
    }

    private static func kind(of result: NSTextCheckingResult) -> Kind? {
        switch result.resultType {
        case .link: result.url?.scheme == "mailto" ? .email : .link
        case .phoneNumber: .phone
        case .date: .date
        case .address: .address
        default: nil
        }
    }

    /// Redacted copies of the pages `matches` touch, by page index. All boxes on a page
    /// go to ``Redactor`` in one pass.
    static func redactedPages(_ document: PDFDocument, matches: [Match]) throws -> [Int: PDFPage] {
        var pages: [Int: PDFPage] = [:]
        for (index, group) in Dictionary(grouping: matches, by: \.page) {
            guard let page = document.page(at: index), let redacted = Redactor.redact(page, rects: group.flatMap(\.rects)) else {
                throw FolioError("Folio couldn't redact page \(index + 1).")
            }
            pages[index] = redacted
        }
        return pages
    }

    /// Fails closed when redacted text may still be readable in the output:
    /// - a matched page is missing;
    /// - a redacted string occurs on the output page more often than it did on the original
    ///   page minus the times it was redacted there (so a short match that repeats elsewhere
    ///   on the page still saves, without trusting selection by area);
    /// - and, as an extra check, the text under a match's rectangles still reads as the match.
    ///
    /// `original` is each matched page's text before redaction, by 0-based page index.
    static func verify(_ document: PDFDocument, removed matches: [Match], original: [Int: String]) throws {
        func refuse(_ page: Int) -> FolioError {
            FolioError("Redacted text is still readable on page \(page + 1), so Folio didn't save the file.")
        }
        for (index, pageMatches) in Dictionary(grouping: matches, by: \.page) {
            guard let page = document.page(at: index), let before = original[index] else { throw refuse(index) }
            let after = normalized(page.string ?? ""), source = normalized(before)
            for (text, redacted) in Dictionary(grouping: pageMatches, by: { normalized($0.text) }) where !text.isEmpty {
                if occurrences(of: text, in: after) > max(0, occurrences(of: text, in: source) - redacted.count) { throw refuse(index) }
            }
            for match in pageMatches {
                let inside = match.rects.map { page.selection(for: $0)?.string ?? "" }.joined()
                if normalized(inside).contains(normalized(match.text)) { throw refuse(index) }
            }
        }
    }

    /// The matched text can also sit outside the pages: in the title, author, subject or keywords, and in bookmark
    /// labels. Drops those attributes and bookmarks (compared the way ``verify`` does), since they can't be blacked out.
    static func scrubMetadata(_ document: PDFDocument, matches: [Match]) {
        let needles = Set(matches.map { normalized($0.text) }).filter { !$0.isEmpty }
        guard !needles.isEmpty else { return }
        func leaks(_ text: String) -> Bool {
            let flat = normalized(text)
            return needles.contains { flat.contains($0) }
        }
        var attributes = document.documentAttributes ?? [:]
        for key in [PDFDocumentAttribute.titleAttribute, .authorAttribute, .subjectAttribute, .keywordsAttribute] {
            guard let value = attributes[key] else { continue }
            let text = (value as? [Any]).map { $0.map { "\($0)" }.joined(separator: " ") } ?? "\(value)"
            if leaks(text) { attributes[key] = nil }
        }
        document.documentAttributes = attributes
        func prune(_ outline: PDFOutline) {
            for i in (0..<outline.numberOfChildren).reversed() {
                guard let child = outline.child(at: i) else { continue }
                if leaks(child.label ?? "") { child.removeFromParent() } else { prune(child) }
            }
        }
        if let root = document.outlineRoot { prune(root) }
    }

    /// Non-overlapping occurrences of `needle` in `haystack`.
    static func occurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var rest = haystack[...]
        while let range = rest.range(of: needle) {
            count += 1
            rest = rest[range.upperBound...]
        }
        return count
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace }
    }

    /// The matches as JSON, for `dry_run`.
    static func report(_ matches: [Match], file: String) -> String {
        struct Report: Encodable {
            let file: String
            let count: Int
            let pages: [Int]
            let matches: [Item]
        }
        struct Item: Encodable {
            let page: Int
            let kind: String
            let text: String
            let rects: [[Double]]
        }
        let items = matches.map { match in
            Item(
                page: match.page + 1, kind: match.kind.rawValue, text: match.text,
                rects: match.rects.map { rect in
                    [rect.minX, rect.minY, rect.width, rect.height].map { (Double($0) * 10).rounded() / 10 }
                })
        }
        let report = Report(file: file, count: matches.count, pages: Array(Set(matches.map { $0.page + 1 })).sorted(), matches: items)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(report)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
