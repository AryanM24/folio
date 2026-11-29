import Foundation

/// Ranking for "find the shot with…": a query against what Vision saw in sampled frames
/// (labels and on-screen text) and against what was said. Pure, so it's tested without media.
nonisolated enum MediaSearch {
    enum Scope: String, CaseIterable, Sendable { case visual, text, spoken }

    /// A stretch of one file, in its own seconds.
    struct Hit: Equatable, Sendable {
        var start: Double
        var end: Double
        /// 0…~1.5: the share of the query found, plus a little for a whole phrase or several frames.
        var score: Double
        /// What matched: `label: mountain (0.82)`, `text: "OPEN"`, `spoken: …`.
        var why: [String]
    }

    static let stopwords: Set<String> = ["a", "an", "the", "of", "in", "on", "with", "and", "at", "to", "for", "is", "are", "my", "some"]

    /// Lower-case words of `text` without stopwords, plurals folded ("cars" is "car").
    static func tokens(_ text: String) -> [String] {
        words(text).filter { !stopwords.contains($0) }
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { stem(String($0)) }
    }

    private static func stem(_ w: String) -> String {
        if w.count > 4, w.hasSuffix("ies") { return String(w.dropLast(3)) + "y" }
        if w.count > 4, w.hasSuffix("es"),
            "sxz".contains(w.dropLast(2).last ?? " ") || w.dropLast(2).hasSuffix("ch") || w.dropLast(2).hasSuffix("sh")
        {
            return String(w.dropLast(2))
        }
        if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss") { return String(w.dropLast()) }
        return w
    }

    // MARK: Frames

    /// One frame against the query: `(score, why)`. Labels count by their confidence; words read
    /// off the picture count fully; `scopes` picks which of the two are used.
    static func score(_ frame: MediaIndex.Frame, tokens: [String], scopes: Set<Scope>) -> (Double, [String]) {
        guard !tokens.isEmpty else { return (0, []) }
        var total = 0.0
        var why: [String] = []
        for token in tokens {
            var best = 0.0
            var reason: String?
            if scopes.contains(.visual) {
                for (label, confidence) in frame.labels where words(label).contains(token) && Double(confidence) > best {
                    best = Double(confidence)
                    reason = "label: \(label) (\(String(format: "%.2f", confidence)))"
                }
            }
            if scopes.contains(.text), best < 1, let line = frame.text.first(where: { words($0).contains(token) }) {
                best = 1
                reason = "text: \"\(line)\""
            }
            total += best
            if let reason, !why.contains(reason) { why.append(reason) }
        }
        return (total / Double(tokens.count), why)
    }

    /// Frames that match, merged into stretches where neighbours match too.
    static func visualHits(_ index: MediaIndex.Index, tokens: [String], scopes: Set<Scope>) -> [Hit] {
        let scored = index.frames.map { f -> (time: Double, score: Double, why: [String]) in
            let (s, why) = score(f, tokens: tokens, scopes: scopes)
            return (f.time, s, why)
        }
        return merge(scored.filter { $0.score > 0 }, step: index.step, duration: index.duration)
    }

    /// Frames ranked by closeness to `reference` (a feature print), merged the same way.
    static func similarHits(
        _ index: MediaIndex.Index, to reference: Data, distance: (Data, Data) -> Float?, limit: Int = 6, maxDistance: Float = 18
    ) -> [Hit] {
        let near = index.frames.compactMap { f -> (time: Double, score: Double, why: [String])? in
            guard let print = f.print, let d = distance(reference, print), d <= maxDistance else { return nil }
            return (f.time, 1 / (1 + Double(d)) * 2, ["similar (distance \(String(format: "%.1f", d)))"])
        }
        .sorted { $0.score > $1.score }.prefix(limit)
        return merge(Array(near), step: index.step, duration: index.duration)
    }

    static func merge(_ frames: [(time: Double, score: Double, why: [String])], step: Double, duration: Double) -> [Hit] {
        var hits: [Hit] = []
        var run: [(time: Double, score: Double, why: [String])] = []
        func flush() {
            guard let first = run.first, let last = run.last else { return }
            let end = duration > 0 ? min(duration, last.time + step / 2) : last.time + step / 2
            var why: [String] = []
            for r in run { for w in r.why where !why.contains(w) { why.append(w) } }
            let best = run.map(\.score).max() ?? 0
            hits.append(
                Hit(
                    start: max(0, first.time - step / 2), end: end, score: best + min(0.3, 0.1 * Double(run.count - 1)),
                    why: Array(why.prefix(6))))
            run = []
        }
        for f in frames.sorted(by: { $0.time < $1.time }) {
            if let last = run.last, f.time - last.time > step * 1.5 { flush() }
            run.append(f)
        }
        flush()
        return hits
    }

    // MARK: Speech

    /// Stretches of speech that contain the query's words, best first and not overlapping. A
    /// run of words that says the whole query in order scores highest.
    static func spokenHits(_ transcript: [Word], tokens: [String], window: Int = 12, maxSeconds: Double = 8) -> [Hit] {
        guard !tokens.isEmpty, !transcript.isEmpty else { return [] }
        let normal = transcript.map { words($0.text).joined() }
        let wanted = Set(tokens)
        // The words that carry meaning, so "sunset over the bay" still reads as one phrase.
        let content = transcript.indices.filter { !stopwords.contains(normal[$0]) }
        var position: [Int: Int] = [:]
        for (k, i) in content.enumerated() { position[i] = k }
        var candidates: [(first: Int, last: Int, score: Double)] = []
        for i in transcript.indices where wanted.contains(normal[i]) {
            var seen = Set<String>()
            var last = i
            var j = i
            while j < transcript.count, j - i < window, transcript[j].range.end.seconds - transcript[i].range.start.seconds <= maxSeconds {
                if wanted.contains(normal[j]), seen.insert(normal[j]).inserted { last = j }
                j += 1
            }
            var score = Double(seen.count) / Double(wanted.count)
            // The query said in one go: "sunset over the bay" in order.
            if tokens.count > 1, let k = position[i], k + tokens.count <= content.count,
                (0..<tokens.count).allSatisfy({ normal[content[k + $0]] == tokens[$0] })
            {
                score += 0.5
                last = max(last, content[k + tokens.count - 1])
            }
            candidates.append((i, last, score))
        }
        var taken: [(first: Int, last: Int, score: Double)] = []
        for c in candidates.sorted(by: { ($0.score, -Double($0.first)) > ($1.score, -Double($1.first)) })
        where !taken.contains(where: { $0.first <= c.last && c.first <= $0.last }) {
            taken.append(c)
        }
        return taken.sorted { $0.first < $1.first }.map { c in
            let said = transcript[c.first...min(c.last, c.first + 14)].map(\.text).joined(separator: " ")
            return Hit(
                start: max(0, transcript[c.first].range.start.seconds - 0.5), end: transcript[c.last].range.end.seconds + 0.5,
                score: c.score,
                why: ["spoken: \"\(said)\""])
        }
    }
}
