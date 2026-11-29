import FolioKit
import Foundation

/// Caption looks and importing subtitle files as cues.
nonisolated extension VideoOps {
    static let maxImportedCues = 20_000

    static let captionOps: [String: OpHandler] = [
        "caption_preset": OpHandler(keys: ["preset", "style"]) { a, p, _ in
            guard let preset = try a.choice("preset", CaptionPreset.self) else {
                throw a.fail("“preset” is required: \(CaptionPreset.allCases.map { snake($0.rawValue) }.joined(separator: ", ")).")
            }
            guard !p.captions.isEmpty else { throw a.fail("There are no captions yet: run captions or import_captions first.") }
            preset.apply(to: &p.captions[0].style)
            // Tweaks on top of the look (size, colour, highlight…) keep the preset's name.
            if let style = try a.object("style") { try captionStyle(style, &p.captions[0].style) }
            return ["preset": snake(preset.rawValue)]
        },
        "import_captions": OpHandler(keys: ["path", "replace", "offset_s", "language", "preset"]) { a, p, context in
            let url = try context.check(try a.requiredString("path"), false)
            guard ["srt", "vtt", "ass", "ssa"].contains(url.pathExtension.lowercased()) else {
                throw a.fail("“path” must be a .srt, .vtt or .ass file.")
            }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= 20_000_000 else { throw a.fail("That subtitle file is too large (over 20 MB).") }
            guard let data = FileManager.default.contents(atPath: url.path(percentEncoded: false)),
                let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
                    ?? String(data: data, encoding: .isoLatin1)
            else { throw a.fail("Couldn't read “\(url.lastPathComponent)”.") }
            let offset = try a.double("offset_s") ?? 0
            guard abs(offset) <= 86_400 else { throw a.fail("“offset_s” is out of range.") }
            let parsed = try CaptionFiles.parse(text)
            guard parsed.count <= maxImportedCues else { throw a.fail("That file has more than \(maxImportedCues) cues.") }
            let cues = parsed.compactMap { cue -> CaptionCue? in
                let start = cue.range.start + Time(seconds: offset), end = cue.range.end + Time(seconds: offset)
                guard end > .zero, end > start else { return nil }
                return CaptionCue(text: cue.text, range: TimeRange(start: max(.zero, start), end: end))
            }
            if p.captions.isEmpty { p.captions.append(CaptionTrack()) }
            if try a.bool("replace") ?? false { p.captions[0].cues = [] }
            if let language = try a.string("language") { p.captions[0].language = language }
            p.captions[0].cues = (p.captions[0].cues + cues).sorted { $0.range.start < $1.range.start }
            if let preset = try a.choice("preset", CaptionPreset.self) { preset.apply(to: &p.captions[0].style) }
            return ["cues": cues.count, "skipped": parsed.count - cues.count]
        },
    ]
}
