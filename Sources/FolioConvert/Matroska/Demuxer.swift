import Foundation

/// One TrackEntry: what the codec configs, the writer and inspect need.
nonisolated struct MatroskaTrack: Sendable {
    enum Kind: String, Sendable { case video, audio, subtitle, other }

    var number: UInt64 = 0
    var kind: Kind = .other
    var codecID = ""
    var codecPrivate = Data()
    /// Nanoseconds per frame, when the muxer wrote it.
    var defaultDuration: UInt64?
    var codecDelay: UInt64 = 0
    var name: String?
    var language: String?
    var width = 0, height = 0, displayWidth = 0, displayHeight = 0
    var bitDepth: Int?
    var chromaHorz: Int?, chromaVert: Int?
    var range: Int?, transfer: Int?, primaries: Int?, matrix: Int?
    var sampleRate: Double = 8000
    var channels = 1
    var audioBitDepth: Int?
    /// Bytes the muxer stripped off the front of every frame (ContentCompAlgo 3), put back on read.
    var strippedHeader = Data()
    /// zlib/bzip2/LZO compression or encryption: Folio can't undo it, so the track can't be copied.
    var undecodable = false
}

nonisolated struct MatroskaFrame {
    let track: UInt64
    /// Presentation time in nanoseconds.
    let time: Int64
    /// Nanoseconds, when the block says.
    let duration: Int64?
    let keyframe: Bool
    let data: Data
    /// Nanoseconds of decoded sound to drop from the end (DiscardPadding): the last packet's padding.
    var discard: Int64 = 0
}

/// Streams frames out of a Matroska or WebM file one block at a time, in file (decode) order.
nonisolated final class MatroskaDemuxer {
    let reader: EBMLReader
    private(set) var docType = ""
    private(set) var tracks: [MatroskaTrack] = []
    /// Nanoseconds per timestamp tick (TimestampScale).
    private(set) var scale: UInt64 = 1_000_000
    private var rawDuration: Double?
    private var segmentStart: UInt64 = 0
    private var segmentEnd: UInt64 = 0
    private var inCluster = false
    private var clusterEnd: UInt64?
    private var clusterTime: Int64 = 0
    private var pending: [MatroskaFrame] = []
    private var byNumber: [UInt64: Int] = [:]

    convenience init(url: URL) throws { try self.init(EBMLReader(url: url)) }

    init(_ reader: EBMLReader) throws {
        self.reader = reader
        try readHeaders()
    }

    /// Seconds, from Info's Duration.
    var duration: Double? { rawDuration.map { $0 * Double(scale) / 1e9 } }

    var progress: Double { reader.length > 0 ? Double(reader.position) / Double(reader.length) : 1 }

    // MARK: Headers

    private func readHeaders() throws {
        let head = try reader.header()
        guard head.id == MKV.ebml else { throw ConvertError(.corruptInput, "This isn't a Matroska or WebM file.") }
        try reader.children(of: head) { e in
            if e.id == MKV.docType { docType = try reader.string(e) }
        }
        guard ["matroska", "webm"].contains(docType) else {
            throw ConvertError(.unsupportedInput, "This EBML file is “\(docType)”, not Matroska or WebM.")
        }
        let segment = try reader.header()
        guard segment.id == MKV.segment else { throw EBML.corrupt("has no Segment") }
        segmentStart = segment.start
        if let end = segment.end {
            guard end <= reader.length else { throw EBML.truncated }
            segmentEnd = end
        } else {
            segmentEnd = reader.length
        }

        var seeks: [UInt32: UInt64] = [:]
        scan: while reader.position < segmentEnd {
            let e = try reader.header()
            switch e.id {
            case MKV.info: try readInfo(e)
            case MKV.tracks: try readTracks(e)
            case MKV.seekHead: try readSeekHead(e, into: &seeks)
            case MKV.cluster:
                try enter(e)
                break scan
            default: try reader.skip(e)
            }
        }
        // Some muxers put Tracks after the first Cluster: follow the SeekHead there and back.
        let resume = reader.position
        if tracks.isEmpty, let offset = seeks[MKV.tracks] { try readAt(offset, MKV.tracks, readTracks) }
        if rawDuration == nil, let offset = seeks[MKV.info] { try readAt(offset, MKV.info, readInfo) }
        try reader.seek(to: resume)
        guard !tracks.isEmpty else { throw EBML.corrupt("has no track list") }
    }

    private func readAt(_ offset: UInt64, _ id: UInt32, _ read: (EBMLElement) throws -> Void) throws {
        let (target, overflow) = segmentStart.addingReportingOverflow(offset)
        guard !overflow, target < segmentEnd else { return }
        try reader.seek(to: target)
        let e = try reader.header()
        if e.id == id { try read(e) }
    }

    private func readSeekHead(_ e: EBMLElement, into seeks: inout [UInt32: UInt64]) throws {
        var found: [UInt32: UInt64] = [:]
        try reader.children(of: e) { seek in
            guard seek.id == MKV.seek else { return }
            var id: UInt32?
            var position: UInt64?
            try reader.children(of: seek) { c in
                if c.id == MKV.seekID { id = UInt32(truncatingIfNeeded: try reader.uint(c)) }
                if c.id == MKV.seekPosition { position = try reader.uint(c) }
            }
            if let id, let position, found[id] == nil { found[id] = position }
        }
        seeks.merge(found) { old, _ in old }
    }

    private func readInfo(_ e: EBMLElement) throws {
        try reader.children(of: e) { c in
            switch c.id {
            case MKV.timestampScale:
                let value = try reader.uint(c)
                guard value > 0, value <= 1_000_000_000 else { throw EBML.corrupt("has an invalid timestamp scale") }
                scale = value
            case MKV.duration: rawDuration = try reader.float(c)
            default: break
            }
        }
    }

    private func readTracks(_ e: EBMLElement) throws {
        try reader.children(of: e) { entry in
            guard entry.id == MKV.trackEntry else { return }
            let track = try readTrack(entry)
            guard track.number > 0, byNumber[track.number] == nil else { return }
            byNumber[track.number] = tracks.count
            tracks.append(track)
        }
    }

    private func readTrack(_ e: EBMLElement) throws -> MatroskaTrack {
        let r = reader
        func small(_ c: EBMLElement) throws -> Int { Int(clamping: try r.uint(c)) }
        var t = MatroskaTrack()
        try r.children(of: e) { c in
            switch c.id {
            case MKV.trackNumber: t.number = try r.uint(c)
            case MKV.trackType:
                t.kind =
                    switch try r.uint(c) {
                    case 1: .video
                    case 2: .audio
                    case 0x11: .subtitle
                    default: .other
                    }
            case MKV.codecID: t.codecID = try r.string(c)
            case MKV.codecPrivate: t.codecPrivate = try r.payload(c, limit: 1 << 24)
            case MKV.defaultDuration: t.defaultDuration = try r.uint(c)
            case MKV.codecDelay: t.codecDelay = try r.uint(c)
            case MKV.name: t.name = try r.string(c)
            case MKV.language: t.language = try r.string(c)
            case MKV.video: try readVideo(c, &t)
            case MKV.audio:
                try r.children(of: c) { a in
                    switch a.id {
                    case MKV.samplingFrequency: t.sampleRate = try r.float(a)
                    case MKV.channels: t.channels = try small(a)
                    case MKV.bitDepth: t.audioBitDepth = try small(a)
                    default: break
                    }
                }
            case MKV.contentEncodings: try readEncodings(c, &t)
            default: break
            }
        }
        return t
    }

    private func readVideo(_ e: EBMLElement, _ t: inout MatroskaTrack) throws {
        let r = reader
        func small(_ c: EBMLElement) throws -> Int { Int(clamping: try r.uint(c)) }
        try r.children(of: e) { v in
            switch v.id {
            case MKV.pixelWidth: t.width = try small(v)
            case MKV.pixelHeight: t.height = try small(v)
            case MKV.displayWidth: t.displayWidth = try small(v)
            case MKV.displayHeight: t.displayHeight = try small(v)
            case MKV.colour:
                try r.children(of: v) { k in
                    switch k.id {
                    case MKV.bitsPerChannel: t.bitDepth = try small(k)
                    case MKV.chromaHorz: t.chromaHorz = try small(k)
                    case MKV.chromaVert: t.chromaVert = try small(k)
                    case MKV.range: t.range = try small(k)
                    case MKV.transfer: t.transfer = try small(k)
                    case MKV.primaries: t.primaries = try small(k)
                    case MKV.matrix: t.matrix = try small(k)
                    default: break
                    }
                }
            default: break
            }
        }
    }

    /// Header stripping (algorithm 3) is undone on read; anything else makes the track uncopyable.
    private func readEncodings(_ e: EBMLElement, _ t: inout MatroskaTrack) throws {
        let r = reader
        try r.children(of: e) { encoding in
            guard encoding.id == MKV.contentEncoding else { return }
            try r.children(of: encoding) { how in
                if how.id == MKV.contentEncryption { t.undecodable = true }
                guard how.id == MKV.contentCompression else { return }
                var algorithm: UInt64 = 0
                var settings = Data()
                try r.children(of: how) { s in
                    if s.id == MKV.compAlgo { algorithm = try r.uint(s) }
                    if s.id == MKV.compSettings { settings = try r.payload(s, limit: 1 << 16) }
                }
                if algorithm == 3 { t.strippedHeader = settings } else { t.undecodable = true }
            }
        }
    }

    private func enter(_ cluster: EBMLElement) throws {
        if let end = cluster.end {
            guard end <= reader.length else { throw EBML.truncated }
            guard end <= segmentEnd else { throw EBML.corrupt("has a cluster that overruns its segment") }
        }
        clusterEnd = cluster.end
        clusterTime = 0
        inCluster = true
    }

    // MARK: Frames

    /// The next frame in file order, or nil at the end of the segment.
    func next() throws -> MatroskaFrame? {
        while pending.isEmpty {
            guard try readBlock() else { return nil }
        }
        return pending.removeFirst()
    }

    private func readBlock() throws -> Bool {
        while true {
            if inCluster, let end = clusterEnd, reader.position >= end { inCluster = false }
            if reader.position >= segmentEnd { return false }
            let e = try reader.header()
            let endsCluster = clusterEnd == nil && MKV.topLevel.contains(e.id)
            if !inCluster || endsCluster {
                inCluster = false
                if e.id == MKV.cluster { try enter(e) } else { try reader.skip(e) }
                continue
            }
            let bound = clusterEnd ?? segmentEnd
            guard let end = e.end, end <= bound else {
                let past = e.end.map { $0 > reader.length } ?? true
                throw past ? EBML.truncated : EBML.corrupt("has a block that overruns its cluster")
            }
            switch e.id {
            case MKV.timestamp: clusterTime = Int64(clamping: try reader.uint(e))
            case MKV.simpleBlock: try parseBlock(try reader.payload(e), duration: nil, keyframe: nil)
            case MKV.blockGroup: try readGroup(e)
            default: try reader.skip(e)
            }
            if !pending.isEmpty { return true }
        }
    }

    private func readGroup(_ e: EBMLElement) throws {
        var block: Data?
        var duration: UInt64?
        var referenced = false
        var discard: Int64 = 0
        try reader.children(of: e) { c in
            switch c.id {
            case MKV.block: block = try reader.payload(c)
            case MKV.blockDuration: duration = try reader.uint(c)
            case MKV.referenceBlock: referenced = true
            case MKV.discardPadding: discard = try reader.int(c)
            default: break
            }
        }
        guard let block else { return }
        let before = pending.count
        try parseBlock(block, duration: duration, keyframe: !referenced)
        // The padding belongs to the block's last frame.
        if discard > 0, pending.count > before { pending[pending.count - 1].discard = discard }
    }

    /// Times use wrapping arithmetic on purpose: a damaged timestamp gives a wrong time, never a trap.
    private func parseBlock(_ data: Data, duration: UInt64?, keyframe: Bool?) throws {
        var cursor = data.startIndex
        let (number, _) = try EBML.vint(data, &cursor)
        guard data.endIndex - cursor >= 3 else { throw EBML.corrupt("has a block that's too short") }
        let relative = Int16(bitPattern: UInt16(data[cursor]) << 8 | UInt16(data[cursor + 1]))
        let flags = data[cursor + 2]
        cursor += 3
        guard let index = byNumber[number] else { return }  // a track that isn't in the list
        let track = tracks[index]
        let ranges = try Self.lace(data, from: cursor, mode: Int(flags >> 1) & 3)
        let tick = Int64(clamping: scale)
        let start = (clusterTime &+ Int64(relative)) &* tick
        let total = duration.map { Int64(clamping: $0) &* tick }
        let step = track.defaultDuration.map { Int64(clamping: $0) } ?? total.map { $0 / Int64(ranges.count) }
        let key = keyframe ?? (flags & 0x80 != 0)
        for (i, range) in ranges.enumerated() {
            let bytes = data.subdata(in: range)
            let time = start &+ Int64(i) &* (step ?? 0)
            let length = ranges.count == 1 ? total ?? step : step
            let payload = track.strippedHeader.isEmpty ? bytes : track.strippedHeader + bytes
            pending.append(MatroskaFrame(track: number, time: time, duration: length, keyframe: key, data: payload))
        }
    }

    /// Byte ranges of the frames in a block's payload, from start (just past the 4-byte block header),
    /// for each lacing mode: 0 none, 1 Xiph, 2 fixed-size, 3 EBML.
    static func lace(_ data: Data, from start: Int, mode: Int) throws -> [Range<Int>] {
        guard mode != 0 else { return [start..<data.endIndex] }
        var cursor = start
        guard cursor < data.endIndex else { throw EBML.corrupt("has an empty laced block") }
        let count = Int(data[cursor]) + 1
        cursor += 1
        var sizes: [Int] = []
        switch mode {
        case 1:
            for _ in 1..<count {
                var size = 0
                while true {
                    guard cursor < data.endIndex else { throw EBML.corrupt("has a laced block that's cut short") }
                    let byte = Int(data[cursor])
                    cursor += 1
                    size += byte
                    if byte != 255 { break }
                }
                sizes.append(size)
            }
        case 3 where count > 1:
            let (first, _) = try EBML.vint(data, &cursor)
            guard first <= UInt64(data.count) else { throw EBML.corrupt("has lace sizes that don't fit") }
            var size = Int(first)
            sizes.append(size)
            for _ in 2..<count {
                let (raw, length) = try EBML.vint(data, &cursor)
                size += Int(raw) - (1 << (7 * length - 1) - 1)
                sizes.append(size)
            }
        case 2:
            let total = data.endIndex - cursor
            guard total > 0, total % count == 0 else { throw EBML.corrupt("has fixed-size laces that don't divide evenly") }
            sizes = Array(repeating: total / count, count: count - 1)
        default: break
        }
        var ranges: [Range<Int>] = []
        var offset = cursor
        for size in sizes {
            guard size >= 0, size <= data.endIndex - offset else { throw EBML.corrupt("has lace sizes that don't fit") }
            ranges.append(offset..<offset + size)
            offset += size
        }
        ranges.append(offset..<data.endIndex)
        return ranges
    }
}
