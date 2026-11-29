import Foundation

/// Page lists as people type them: "1-3, 7, 10-8". One-based and inclusive; a reversed
/// range counts down. `nil` when any part is malformed or outside 1…pageCount.
nonisolated enum PageRanges {
    static func parse(_ text: String, pageCount: Int) -> [Int]? {
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty, pageCount > 0 else { return nil }
        var pages: [Int] = []
        for part in parts {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(ends.count), let first = Int(ends[0]), let last = Int(ends.last!),
                (1...pageCount).contains(first), (1...pageCount).contains(last)
            else { return nil }
            pages += first <= last ? Array(first...last) : Array((last...first).reversed())
        }
        return pages.map { $0 - 1 }
    }
}
