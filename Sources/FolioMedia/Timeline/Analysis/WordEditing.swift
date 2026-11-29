import FolioKit
import Foundation

/// Stutters and restarts in a run of words: "I I think", "we should we should go".
///
/// Finds the earlier copy of any word or short phrase said again straight away, so cutting it
/// leaves the last (usually the cleanest) take. A repeat across a sentence end, or after a
/// long pause, is writing, not stammering, and stays; so do emphatic doubles like "very very".
nonisolated enum RepeatedWords {
    /// Single words that are repeated on purpose.
    static let emphatic: Set<String> = ["no", "very", "so", "ha", "bye", "really", "more", "yes", "yeah", "go"]

    /// Positions in `words` of the earlier copies. `maxPhrase` is the longest phrase checked
    /// (in words) and `maxGap` the longest silence between the copies.
    static func find(
        in words: [TimelineWord], maxPhrase: Int = 4, maxGap: Time = Time(value: 4, timescale: 5), keepEmphatic: Bool = true
    ) -> Set<Int> {
        let tokens = words.map { FillerWords.normalized($0.text) }
        var found = Set<Int>()
        var i = 0
        while i < words.count {
            var matched = false
            for n in stride(from: min(maxPhrase, (words.count - i) / 2), through: 1, by: -1) {
                let (a, b) = (i..<i + n, i + n..<i + 2 * n)
                guard tokens[a].elementsEqual(tokens[b]), tokens[a].allSatisfy({ !$0.isEmpty }) else { continue }
                if n == 1, keepEmphatic, emphatic.contains(tokens[i]) { continue }
                let last = words[i + n - 1]
                if last.text.last.map({ ".?!…".contains($0) }) == true { continue }
                if words[i + n].range.start - last.range.end > maxGap { continue }
                found.formUnion(a)
                i += n
                matched = true
                break
            }
            if !matched { i += 1 }
        }
        return found
    }
}

/// Word indices as an agent writes them: `[5, [12, 18]]` is word 5 and words 12 to 18.
nonisolated enum WordSelection {
    /// The indices in `raw` that fall in `0..<count`, and those that don't.
    static func resolve(_ raw: [Any], count: Int) throws -> (selected: Set<Int>, ignored: [Int]) {
        var selected = Set<Int>(), ignored: [Int] = []
        func index(_ value: Any) -> Int? {
            guard let n = value as? NSNumber, !isBool(value), n.doubleValue.isFinite, n.doubleValue == n.doubleValue.rounded() else {
                return nil
            }
            return Int(n.doubleValue)
        }
        for (position, element) in raw.enumerated() {
            let span: (Int, Int)
            if let n = index(element) {
                span = (n, n)
            } else if let pair = element as? [Any], pair.count == 2, let a = index(pair[0]), let b = index(pair[1]) {
                span = (min(a, b), max(a, b))
            } else {
                throw FolioError("words[\(position)] must be an index or an [first, last] pair of whole numbers.")
            }
            // Clamped first, so a huge span can't loop billions of times.
            if span.1 < 0 || span.0 >= count { ignored.append(span.0); continue }
            if span.0 < 0 { ignored.append(span.0) }
            if span.1 >= count { ignored.append(span.1) }
            selected.formUnion(max(0, span.0)...min(count - 1, span.1))
        }
        return (selected, ignored)
    }
}
