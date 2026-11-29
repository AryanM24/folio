public import AVFoundation
import CoreImage
import CoreText

/// SRT, WebVTT and ASS: parsed, written and converted, plus the subtitle tools that need a movie
/// (extract a track, add one, burn one in). The timeline's caption files use the same parser.
public nonisolated enum Subtitles {
    /// One cue in whole milliseconds, which every one of these formats can hold exactly.
    public struct Cue: Equatable, Sendable {
        public var start: Int
        public var end: Int
        public var text: String

        public init(start: Int, end: Int, text: String) {
            self.start = start
            self.end = end
            self.text = text
        }
    }

    // MARK: Reading

    /// Reads SRT, WebVTT (a `WEBVTT` header) or ASS/SSA (an `[Events]` section). SRT/VTT cue
    /// numbers, cue identifiers and settings, NOTE/STYLE/REGION blocks and CRLF line ends are
    /// accepted. Throws on a timing line that isn't one.
    public static func parse(_ text: String) throws -> [Cue] {
        var lines = text.replacing("\r\n", with: "\n").replacing("\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        if let first = lines.first, first.hasPrefix("\u{FEFF}") { lines[0] = first.dropFirst() }
        if lines.contains(where: { $0.trimmingCharacters(in: .whitespaces).lowercased() == "[events]" }) { return try ass(lines) }
        let isVTT = lines.first?.hasPrefix("WEBVTT") ?? false
        var cues: [Cue] = []
        var block: [Substring] = []
        var blockStart = 0
        func flush() throws {
            defer { block = [] }
            guard let arrow = block.firstIndex(where: { $0.contains("-->") }) else { return }
            if isVTT, let head = block.first, ["NOTE", "STYLE", "REGION"].contains(where: { head.hasPrefix($0) }) { return }
            let parts = block[arrow].components(separatedBy: "-->")
            let endField = parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
            guard let start = milliseconds(parts[0].trimmingCharacters(in: .whitespaces)), let end = milliseconds(endField), end >= start
            else {
                throw ConvertError(.corruptInput, "Line \(blockStart + arrow + 1) isn't a valid subtitle timing: “\(block[arrow])”.")
            }
            var body = block[(arrow + 1)...].joined(separator: "\n")
            if isVTT { body = body.replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&amp;", with: "&") }
            cues.append(Cue(start: start, end: end, text: body))
        }
        for (i, line) in lines.enumerated() {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                try flush()
                blockStart = i + 1
            } else {
                block.append(line)
            }
        }
        try flush()
        return cues
    }

    /// ASS/SSA `Dialogue:` lines, in the field order the `[Events]` `Format:` line gives.
    /// Styles and positioning are dropped: override tags (`{\i1}`) go, `\N` becomes a line break.
    private static func ass(_ lines: [Substring]) throws -> [Cue] {
        var fields = ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"]
        var inEvents = false
        var cues: [Cue] = []
        for (i, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inEvents = line.lowercased() == "[events]"
                continue
            }
            guard inEvents, let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...]
            if key == "format" {
                fields = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                continue
            }
            guard key == "dialogue", let s = fields.firstIndex(of: "start"), let e = fields.firstIndex(of: "end"),
                let t = fields.firstIndex(of: "text")
            else { continue }
            // The text is the last field and may hold commas itself.
            let parts = value.split(separator: ",", maxSplits: fields.count - 1, omittingEmptySubsequences: false)
            guard parts.count == fields.count, let start = milliseconds(parts[s].trimmingCharacters(in: .whitespaces)),
                let end = milliseconds(parts[e].trimmingCharacters(in: .whitespaces)), end >= start
            else { throw ConvertError(.corruptInput, "Line \(i + 1) isn't a valid ASS dialogue line: “\(line)”.") }
            let text = String(parts[t]).replacing(/\{[^}]*\}/, with: "").replacing("\\N", with: "\n").replacing("\\n", with: "\n")
                .replacing("\\h", with: " ")
            cues.append(Cue(start: start, end: end, text: text))
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// `hh:mm:ss,mmm`, `hh:mm:ss.mmm`, VTT's short `mm:ss.mmm` or ASS's `h:mm:ss.cc`, as exact milliseconds.
    public static func milliseconds(_ field: String) -> Int? {
        let clock = field.split(separator: ":")
        guard (2...3).contains(clock.count), let last = clock.last else { return nil }
        let secondParts = last.split(whereSeparator: { $0 == "," || $0 == "." })
        guard (1...2).contains(secondParts.count), let s = Int(secondParts[0]), s < 60 else { return nil }
        let fraction = secondParts.count == 2 ? String(secondParts[1]) : "0"
        guard let digits = Int(fraction), fraction.count <= 3 else { return nil }
        let ms = digits * [1000, 100, 10, 1][fraction.count]
        let numbers = clock.dropLast().map { Int($0) }
        guard !numbers.contains(nil) else { return nil }
        let units = numbers.compactMap(\.self)
        let minutes = units.count == 2 ? units[0] * 60 + units[1] : units[0]
        return (minutes * 60 + s) * 1000 + ms
    }

    // MARK: Writing

    public static func srt(_ cues: [Cue]) -> String {
        cues.enumerated().map { i, cue in "\(i + 1)\n\(stamp(cue.start, ",")) --> \(stamp(cue.end, ","))\n\(cueText(cue.text))\n" }
            .joined(separator: "\n")
    }

    public static func vtt(_ cues: [Cue]) -> String {
        let body = cues.map { cue in
            let text = cueText(cue.text).replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
            return "\(stamp(cue.start, ".")) --> \(stamp(cue.end, "."))\n\(text)\n"
        }
        return (["WEBVTT\n"] + body).joined(separator: "\n")
    }

    /// Cue text with its blank lines dropped: in SRT and VTT a blank line ends the cue, so one
    /// inside the text would start a new cue when the file is read back.
    static func cueText(_ text: String) -> String {
        text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline)
            .filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
    }

    /// A value safe inside an ASS `Style:` line, whose fields are comma-separated: commas and
    /// line breaks are dropped.
    public static func assStyleField(_ value: String) -> String {
        String(value.filter { $0 != "," && !$0.isNewline })
    }

    /// A plain white style for a 1080p canvas, for files converted from SRT or VTT.
    public static let defaultASSStyle =
        "Style: Default,Helvetica,54,&H00FFFFFF,&H00FFFFFF,&H00000000,&H80000000,0,0,0,0,100,100,0,0,1,2,0,2,54,54,54,1"

    /// Advanced SubStation Alpha with one `Default` style line. Times are centiseconds and line
    /// breaks are `\N`, as the format requires.
    public static func ass(_ cues: [Cue], width: Int = 1920, height: Int = 1080, style: String = defaultASSStyle) -> String {
        let events = cues.map { cue in
            "Dialogue: 0,\(assStamp(cue.start)),\(assStamp(cue.end)),Default,,0,0,0,,\(cue.text.replacing("\r\n", with: "\n").replacing("\n", with: "\\N"))"
        }
        return """
            [Script Info]
            ScriptType: v4.00+
            PlayResX: \(width)
            PlayResY: \(height)
            WrapStyle: 0

            [V4+ Styles]
            Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, \
            StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
            \(style)

            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

            """ + events.joined(separator: "\n") + "\n"
    }

    public static func write(_ cues: [Cue], as format: Format) -> String {
        switch format {
        case .vtt: vtt(cues)
        case .ass: ass(cues)
        default: srt(cues)
        }
    }

    /// `hh:mm:ss<sep>mmm`.
    private static func stamp(_ ms: Int, _ separator: String) -> String {
        let ms = max(0, ms)
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, separator, ms % 1000)
    }

    /// `h:mm:ss.cc`.
    private static func assStamp(_ ms: Int) -> String {
        let cs = (max(0, ms) + 5) / 10
        return String(format: "%d:%02d:%02d.%02d", cs / 360_000, cs / 6000 % 60, cs / 100 % 60, cs % 100)
    }

    /// A subtitle file as cues. UTF-8 first; older SRT files are often Windows-1252.
    public static func read(_ url: URL) throws -> [Cue] {
        let text: String
        if let utf8 = try? String(contentsOf: url, encoding: .utf8) {
            text = utf8
        } else if let latin = try? String(contentsOf: url, encoding: .windowsCP1252) {
            text = latin
        } else {
            throw ConvertError(.corruptInput, "Couldn't read “\(url.lastPathComponent)” as text.")
        }
        return try parse(text)
    }
}

/// Subtitle conversions (srt, vtt, ass), plus extracting, adding and burning in subtitle tracks.
public nonisolated enum SubtitleConverter: FamilyConverter {
    public static let family: Format.Family = .subtitle
    static let formats: [Format] = [.srt, .vtt, .ass]

    public static func targets(from source: Format) -> [Target] {
        guard formats.contains(source) else { return [] }
        return formats.filter { $0 != source }.map { to in
            if source == .ass {
                return Target(
                    to: to, fidelity: .visuallyLossless, losslessAvailable: false, drops: ["styles", "positioning"],
                    notes: "Keeps the timing and text; styles and override tags are dropped.")
            }
            return Target(
                to: to, fidelity: .lossless, losslessAvailable: true, drops: source == .vtt ? ["cue settings"] : [],
                notes: to == .ass ? "One plain white style." : nil)
        }
    }

    public static func convert(_ job: Job) async throws -> Outcome {
        let cues = try Subtitles.read(job.input)
        return try write(cues, job: job, method: "convert", fidelity: job.source == .ass ? .visuallyLossless : .lossless)
    }

    public static func inspect(_ url: URL, format: Format) async throws -> [String: JSONValue] {
        let cues = try Subtitles.read(url)
        return ["cues": .int(Int64(cues.count)), "duration_s": .double(Double(cues.map(\.end).max() ?? 0) / 1000)]
    }

    public static func extract(_ url: URL, format: Format, as kind: ExtractKind, options: ExtractOptions) async throws -> String {
        try Subtitles.read(url).map(\.text).joined(separator: "\n")
    }

    /// Writes `cues` as `job.target` and checks the file reads back to the same cues.
    static func write(_ cues: [Subtitles.Cue], job: Job, method: String, fidelity: Fidelity, dropped: [String] = []) throws -> Outcome {
        try Subtitles.write(cues, as: job.target).write(to: job.output, atomically: false, encoding: .utf8)
        // ASS keeps centiseconds, so a millisecond cue rounds by up to 5 ms there.
        let tolerance = job.target == .ass ? 5 : 0
        let back = try Subtitles.read(job.output)
        let same =
            back.count == cues.count
            && zip(back, cues).allSatisfy { a, b in
                a.text == b.text && abs(a.start - b.start) <= tolerance && abs(a.end - b.end) <= tolerance
            }
        return Outcome(
            fidelity: fidelity, method: method, details: ["cues": .int(Int64(cues.count))], dropped: dropped,
            verification: Verification(passed: same, checks: ["reads back to the same cues"]))
    }

    // MARK: Subtitles in movies

    /// Video → srt/vtt: the first subtitle track (tx3g, or WebVTT in MP4) as a file.
    static func extractTrack(_ job: Job) async throws -> Outcome {
        let cues = try await cues(inMovie: job.input)
        guard !cues.isEmpty else {
            throw ConvertError(
                .unsupportedInput, "This video has no subtitle track to extract.", hint: "Burned-in subtitles are part of the picture.")
        }
        return try write(cues, job: job, method: "extract", fidelity: .lossless, dropped: ["video", "audio"])
    }

    /// The cues of a movie's first enabled subtitle or text track. Empty when it has none.
    public static func cues(inMovie url: URL) async throws -> [Subtitles.Cue] {
        let asset = AVURLAsset(url: url)
        var track = try await asset.loadTracks(withMediaType: .subtitle).first
        if track == nil {
            // Chapter lists are text tracks too, but disabled.
            for candidate in try await asset.loadTracks(withMediaType: .text) where try await candidate.load(.isEnabled) {
                track = candidate
                break
            }
        }
        guard let track else { return [] }
        let job = UncheckedSendable((asset, track))
        return try await offPool {
            let (asset, track) = job.value
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            guard reader.startReading() else {
                throw ConvertError(.corruptInput, "Couldn't read the subtitles: \(reader.error?.localizedDescription ?? "unknown error")")
            }
            var cues: [Subtitles.Cue] = []
            while let sample = output.copyNextSampleBuffer() {
                let range = CMTimeRange(start: sample.presentationTimeStamp, duration: sample.duration)
                guard let bytes = try? sample.dataBuffer?.dataBytes(), let format = sample.formatDescription, range.duration.isNumeric
                else { continue }
                let text = Self.text(bytes, subtype: CMFormatDescriptionGetMediaSubType(format))
                guard !text.isEmpty else { continue }  // the empty samples that end each cue
                cues.append(
                    Subtitles.Cue(
                        start: Int((range.start.seconds * 1000).rounded()), end: Int((range.end.seconds * 1000).rounded()), text: text))
            }
            if reader.status == .failed {
                throw ConvertError(.corruptInput, "Couldn't read the subtitles: \(reader.error?.localizedDescription ?? "unknown error")")
            }
            return cues
        }
    }

    /// A text sample's words: tx3g/text is a 16-bit length then UTF-8 (or UTF-16 with a BOM);
    /// WebVTT in MP4 (`wvtt`) is `vttc` boxes holding `payl` boxes.
    static func text(_ data: Data, subtype: FourCharCode) -> String {
        let bytes = [UInt8](data)
        if subtype == 0x7776_7474 {  // wvtt
            return boxes(bytes[...]).filter { $0.type == "vttc" }.compactMap { cue in
                boxes(cue.body).first { $0.type == "payl" }.map { String(decoding: $0.body, as: UTF8.self) }
            }.joined(separator: "\n")
        }
        guard bytes.count >= 2 else { return "" }
        let length = min(Int(bytes[0]) * 256 + Int(bytes[1]), bytes.count - 2)
        let body = bytes[2..<(2 + length)]
        if body.starts(with: [0xFE, 0xFF]) { return String(data: Data(body.dropFirst(2)), encoding: .utf16BigEndian) ?? "" }
        return String(decoding: body, as: UTF8.self)
    }

    /// ISO BMFF boxes: a 32-bit big-endian size (header included), then a four-letter type.
    private static func boxes(_ bytes: ArraySlice<UInt8>) -> [(type: String, body: ArraySlice<UInt8>)] {
        var out: [(type: String, body: ArraySlice<UInt8>)] = []
        var at = bytes.startIndex
        while at + 8 <= bytes.endIndex {
            let size = bytes[at..<(at + 4)].reduce(0) { $0 * 256 + Int($1) }
            guard size >= 8, at + size <= bytes.endIndex else { break }
            out.append((String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self), bytes[(at + 8)..<(at + size)]))
            at += size
        }
        return out
    }

    /// Copies `movie` without re-encoding and adds `subtitles` (srt, vtt or ass) as a soft
    /// tx3g track that players list in their subtitle menu. The movie's own subtitles and chapters stay.
    public static func add(
        _ subtitles: URL, to movie: URL, language: String = "en-US", output: URL, fileType: AVFileType = .mov
    ) async throws {
        let cues = try Subtitles.read(subtitles)
        guard !cues.isEmpty else { throw ConvertError(.unsupportedInput, "“\(subtitles.lastPathComponent)” has no cues.") }
        let duration = try await AVURLAsset(url: movie).load(.duration)
        try await CompositionEncoder.addText(
            to: movie, subtitles: filled(cues, until: duration), chapters: [], language: language, output: output, fileType: fileType)
    }

    /// Cues as tx3g samples, with empty ones in the gaps so each cue leaves on time. Overlapping cues: the earlier wins.
    static func filled(_ cues: [Subtitles.Cue], until end: CMTime) -> [TimedText] {
        let ms = { (value: Int) in CMTime(value: CMTimeValue(value), timescale: 1000) }
        var out: [TimedText] = []
        var cursor = CMTime.zero
        for cue in cues.sorted(by: { $0.start < $1.start }) {
            let start = max(ms(cue.start), cursor), stop = min(ms(cue.end), end)
            guard stop > start else { continue }
            if start > cursor { out.append(TimedText(text: "", range: CMTimeRange(start: cursor, end: start))) }
            out.append(TimedText(text: cue.text, range: CMTimeRange(start: start, end: stop)))
            cursor = stop
        }
        if end > cursor, !out.isEmpty { out.append(TimedText(text: "", range: CMTimeRange(start: cursor, end: end))) }
        return out
    }

    /// Re-encodes `movie` (HEVC, AAC) with `subtitles` drawn into the picture: white text on a
    /// translucent band, bottom centre, sized to the frame height.
    public static func burnIn(
        _ subtitles: URL, into movie: URL, output: URL, fileType: AVFileType = .mov,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        let cues = try Subtitles.read(subtitles)
        guard !cues.isEmpty else { throw ConvertError(.unsupportedInput, "“\(subtitles.lastPathComponent)” has no cues.") }
        let asset = AVURLAsset(url: movie)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw ConvertError(.unsupportedInput, "This file has no video to draw subtitles on.")
        }
        let (size, transform) = try await video.load(.naturalSize, .preferredTransform)
        let shown = CGRect(origin: .zero, size: size).applying(transform).size
        let height = abs(shown.height)
        // Turned movies (phones held upright) get their captions upright and at the bottom of the picture as shown.
        // Where the composition hands over frames as stored rather than as shown, turn them first.
        let orientation = orientation(of: transform)
        let stored = orientation != .up && abs(shown.width) != size.width ? size : nil
        // shortcut: every overlay is drawn up front; fine for a film's worth of cues, draw lazily if that ever shows up in memory.
        let overlays = UncheckedSendable(
            cues.map { (start: Double($0.start) / 1000, end: Double($0.end) / 1000, image: caption($0.text, height: height)) })
        let composition = try await AVMutableVideoComposition.videoComposition(with: asset) { request in
            let t = request.compositionTime.seconds
            var frame = request.sourceImage
            if let stored, frame.extent.size == stored {
                frame = frame.oriented(orientation)
                frame = frame.transformed(by: CGAffineTransform(translationX: -frame.extent.minX, y: -frame.extent.minY))
            }
            guard let cue = overlays.value.first(where: { t >= $0.start && t < $0.end }), let image = cue.image else {
                return request.finish(with: frame, context: nil)
            }
            let x = (frame.extent.midX - image.extent.width / 2).rounded(), y = (frame.extent.minY + height * 0.06).rounded()
            request.finish(with: image.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: frame), context: nil)
        }
        _ = try await CompositionEncoder.encode(
            asset, videoComposition: composition, settings: EncodeSettings(audio: .aac(bitrate: 160_000), fileType: fileType), to: output,
            progress: progress)
    }

    /// The quarter turn a track's preferred transform shows its frames at (mirroring is ignored).
    static func orientation(of transform: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (transform.a.rounded(), transform.b.rounded()) {
        case (0, 1): .right
        case (0, -1): .left
        case (-1, 0): .down
        default: .up
        }
    }

    /// One cue as an image: centred lines of white text on a 60 % black band.
    static func caption(_ text: String, height: CGFloat) -> CIImage? {
        let fontSize = max(12, (height * 0.05).rounded())
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1),
        ]
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            CTLineCreateWithAttributedString(NSAttributedString(string: String($0), attributes: attributes))
        }
        let lineHeight = (CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)).rounded(.up)
        let pad = (fontSize * 0.4).rounded()
        let widest = lines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }.max() ?? 0
        let width = Int(widest.rounded(.up) + pad * 2), bandHeight = Int(lineHeight * CGFloat(lines.count) + pad * 2)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: bandHeight, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.6))
        context.fill(CGRect(x: 0, y: 0, width: width, height: bandHeight))
        for (i, line) in lines.enumerated() {
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            // Core Graphics counts up from the bottom; the first line goes on top.
            let baseline = CGFloat(bandHeight) - pad - lineHeight * CGFloat(i + 1) + CTFontGetDescent(font)
            context.textPosition = CGPoint(x: (CGFloat(width) - lineWidth) / 2, y: baseline)
            CTLineDraw(line, context)
        }
        return context.makeImage().map { CIImage(cgImage: $0) }
    }
}
