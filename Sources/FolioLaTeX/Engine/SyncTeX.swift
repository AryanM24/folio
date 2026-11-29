public import Foundation

/// Reads a `.synctex(.gz)` file so a click in the PDF finds its source line, and a source
/// line finds its place in the PDF. Coordinates are PDF points from the page's top-left.
public nonisolated struct SyncTeX: Sendable {
    public struct Record: Sendable, Equatable {
        public enum Kind: UInt8, Sendable { case hbox, vbox, void, point }
        public var kind: Kind
        /// Zero-based page index.
        public var page: Int
        public var tag: Int
        /// One-based source line.
        public var line: Int
        public var x: Double
        /// Baseline, measured down from the top of the page.
        public var y: Double
        public var width: Double
        public var height: Double
        public var depth: Double

        /// The box in top-left page coordinates (y grows downward).
        public var rect: CGRect { CGRect(x: x, y: y - height, width: max(width, 1), height: max(height + depth, 1)) }
    }

    public var inputs: [Int: String] = [:]
    public var records: [Record] = []

    public init?(url: URL) {
        guard var data = try? Data(contentsOf: url) else { return nil }
        if url.pathExtension == "gz" {
            guard let inflated = Self.gunzip(data) else { return nil }
            data = inflated
        }
        self.init(data: data)
    }

    public init(data: Data) {
        var unit = 1.0
        var magnification = 1000.0
        var xOffset = 0.0
        var yOffset = 0.0
        var page = -1
        var inContent = false
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var start = 0
            let n = bytes.count
            func scale(_ v: Double) -> Double { v * unit * magnification / 1000 / 65536 * 72 / 72.27 }
            while start < n {
                var end = start
                while end < n, bytes[end] != 10 { end += 1 }
                let line = UnsafeBufferPointer(rebasing: bytes[start..<end])
                start = end + 1
                guard let first = line.first else { continue }
                if !inContent {
                    let text = String(decoding: line, as: UTF8.self)
                    if text.hasPrefix("Input:") {
                        let parts = text.dropFirst(6).split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                        if parts.count == 2, let tag = Int(parts[0]), !parts[1].isEmpty { inputs[tag] = String(parts[1]) }
                    } else if text.hasPrefix("Unit:") {
                        unit = Double(text.dropFirst(5)) ?? 1
                    } else if text.hasPrefix("Magnification:") {
                        magnification = Double(text.dropFirst(14)) ?? 1000
                    } else if text.hasPrefix("X Offset:") {
                        xOffset = Double(text.dropFirst(9)) ?? 0
                    } else if text.hasPrefix("Y Offset:") {
                        yOffset = Double(text.dropFirst(9)) ?? 0
                    } else if text.hasPrefix("Content:") {
                        inContent = true
                    }
                    continue
                }
                switch first {
                case UInt8(ascii: "{"):
                    page = (Self.int(line, from: 1) ?? (page + 2)) - 1
                case UInt8(ascii: "("), UInt8(ascii: "["), UInt8(ascii: "h"), UInt8(ascii: "v"), UInt8(ascii: "x"), UInt8(ascii: "k"),
                    UInt8(ascii: "g"), UInt8(ascii: "$"):
                    guard page >= 0, let numbers = Self.numbers(line), numbers.count >= 4 else { continue }
                    let kind: Record.Kind =
                        switch first {
                        case UInt8(ascii: "("): .hbox
                        case UInt8(ascii: "["): .vbox
                        case UInt8(ascii: "h"), UInt8(ascii: "v"): .void
                        default: .point
                        }
                    // tag,line[,column]:x,y[:W,H,D]
                    var commas = 0
                    for byte in line { if byte == 58 { break } else if byte == 44 { commas += 1 } }
                    let hasColumn = commas >= 2
                    let o = hasColumn ? 1 : 0
                    let x = scale(numbers[2 + o] + xOffset)
                    let y = scale(numbers[3 + o] + yOffset)
                    let w = numbers.count > 4 + o ? scale(numbers[4 + o]) : 0
                    let h = numbers.count > 5 + o ? scale(numbers[5 + o]) : 0
                    let d = numbers.count > 6 + o ? scale(numbers[6 + o]) : 0
                    records.append(
                        Record(
                            kind: kind, page: page, tag: Int(numbers[0]), line: Int(numbers[1]), x: x, y: y, width: kind == .point ? 0 : w,
                            height: h, depth: d))
                case UInt8(ascii: "I"):
                    // A late Input line inside content (when files are \input mid-document).
                    let text = String(decoding: line, as: UTF8.self)
                    if text.hasPrefix("Input:") {
                        let parts = text.dropFirst(6).split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                        if parts.count == 2, let tag = Int(parts[0]), !parts[1].isEmpty { inputs[tag] = String(parts[1]) }
                    }
                default:
                    continue
                }
            }
        }
    }

    /// The tag of a source file, matched by resolved path (SyncTeX may write `./chap.tex`).
    public func tag(for file: URL) -> Int? {
        let target = file.standardizedFileURL.resolvingSymlinksInPath().path
        let targetName = file.deletingPathExtension().lastPathComponent
        return inputs.first { _, path in
            URL(filePath: path).standardizedFileURL.resolvingSymlinksInPath().path == target
        }?.key
            ?? inputs.first { _, path in
                let url = URL(filePath: path)
                return url.deletingPathExtension().lastPathComponent == targetName
            }?.key
    }

    /// Where a source line is typeset: page and box. Lines that produce no output (comments,
    /// blank lines) map to the next line that does.
    public func forward(file: URL, line: Int) -> (page: Int, rect: CGRect)? {
        guard let tag = tag(for: file) else { return nil }
        let candidates = records.filter { $0.tag == tag && $0.kind != .vbox }
        guard !candidates.isEmpty else { return nil }
        let lines = Set(candidates.map(\.line))
        let target = lines.filter { $0 >= line }.min() ?? lines.max()!
        let hits = candidates.filter { $0.line == target }
        guard let page = hits.map(\.page).min() else { return nil }
        let onPage = hits.filter { $0.page == page }
        let boxes = onPage.filter { $0.kind == .hbox }
        let rect = (boxes.isEmpty ? onPage : boxes).map(\.rect).reduce(CGRect.null) { $0.union($1) }
        return (page, rect)
    }

    /// The source line typeset at a point on a page (top-left coordinates).
    public func inverse(page: Int, point: CGPoint) -> (file: String, line: Int)? {
        let onPage = records.filter { $0.page == page }
        // The smallest horizontal box around the point is the line that was clicked.
        let containing = onPage.filter { $0.kind == .hbox && $0.rect.insetBy(dx: -1, dy: -2).contains(point) }
        if let best = containing.min(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }),
            let file = inputs[best.tag], best.line > 0
        {
            // Inside that box, the nearest glyph-level record is more exact (long paragraphs span lines).
            let near = onPage.filter {
                $0.kind == .point && $0.tag == best.tag && best.rect.insetBy(dx: -1, dy: -2).contains(CGPoint(x: $0.x, y: $0.y - 1))
            }
            .min { hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y) }
            return (file, near?.line ?? best.line)
        }
        let nearest = onPage.filter { $0.line > 0 }.min { distance($0, point) < distance($1, point) }
        guard let nearest, let file = inputs[nearest.tag] else { return nil }
        return (file, nearest.line)
    }

    private func distance(_ r: Record, _ p: CGPoint) -> Double {
        let rect = r.rect
        let dx = max(rect.minX - p.x, 0, p.x - rect.maxX)
        let dy = max(rect.minY - p.y, 0, p.y - rect.maxY)
        return hypot(dx, dy)
    }

    // MARK: Parsing helpers

    static func int(_ line: UnsafeBufferPointer<UInt8>, from index: Int) -> Int? {
        var value = 0
        var any = false
        var i = index
        while i < line.count, line[i] >= 48, line[i] <= 57 {
            value = value * 10 + Int(line[i] - 48)
            any = true
            i += 1
        }
        return any ? value : nil
    }

    /// All the integers on a record line, in order (separators are `,` and `:`).
    static func numbers(_ line: UnsafeBufferPointer<UInt8>) -> [Double]? {
        var out: [Double] = []
        out.reserveCapacity(8)
        var i = 1
        while i < line.count {
            var negative = false
            if line[i] == 45 {
                negative = true
                i += 1
            }
            var value = 0
            var any = false
            while i < line.count, line[i] >= 48, line[i] <= 57 {
                value = value * 10 + Int(line[i] - 48)
                any = true
                i += 1
            }
            if any { out.append(Double(negative ? -value : value)) }
            i += 1
        }
        return out
    }

    /// gzip = 10-byte header (+ optional fields) + raw DEFLATE + 8-byte trailer.
    static func gunzip(_ data: Data) -> Data? {
        let bytes = [UInt8](data.prefix(4096))
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else { return nil }
        let flags = bytes[3]
        var offset = 10
        if flags & 4 != 0 { offset += 2 + Int(bytes[offset]) + Int(bytes[offset + 1]) << 8 }
        if flags & 8 != 0 {
            while offset < bytes.count, bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 16 != 0 {
            while offset < bytes.count, bytes[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 2 != 0 { offset += 2 }
        guard offset < data.count - 8 else { return nil }
        let body = data.subdata(in: (data.startIndex + offset)..<(data.endIndex - 8))
        return try? (body as NSData).decompressed(using: .zlib) as Data
    }
}
