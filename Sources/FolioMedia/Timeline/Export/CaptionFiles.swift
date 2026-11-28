import FolioConvert
import FolioKit
import Foundation

/// One subtitle as files and the subtitle track hold it: timeline time and plain text.
nonisolated struct SubtitleCue: Equatable, Sendable {
    var range: TimeRange
    var text: String

    /// A typed caption for the model (timeline time, no source).
    var captionCue: CaptionCue { CaptionCue(text: text, range: range) }
}

nonisolated extension Project {
    /// What the export writes for `track`: its cues in timeline time, cut words removed.
    func subtitleCues(_ track: CaptionTrack) -> [SubtitleCue] {
        resolvedCues(track).map { SubtitleCue(range: $0.range, text: $0.text) }
    }
}

/// SRT, WebVTT and a basic ASS export for the timeline: model time in and out, with the
/// parsing and writing shared with the converter (`Subtitles` in FolioConvert).
nonisolated enum CaptionFiles {
    static func srt(_ cues: [SubtitleCue]) -> String { Subtitles.srt(cues.map(\.file)) }

    static func vtt(_ cues: [SubtitleCue]) -> String { Subtitles.vtt(cues.map(\.file)) }

    /// Advanced SubStation Alpha with one style taken from the caption style.
    static func ass(_ cues: [SubtitleCue], canvas: CanvasSize, style: CaptionStyle = CaptionStyle()) -> String {
        let h = Double(canvas.height)
        let size = Int((style.text.size * h).rounded())
        let alignment = style.placement == .top ? 8 : 2
        let margin = Int((style.margin * h).rounded())
        let font = Subtitles.assStyleField(style.text.fontName ?? "Helvetica")
        let bold = style.text.weight == .regular || style.text.weight == .medium ? 0 : -1
        let line =
            "Style: Default,\(font),\(size),&H00FFFFFF,&H00FFFFFF,&H00000000,&H80000000,\(bold),0,0,0,100,100,0,0,1,2,0,\(alignment),"
            + "\(margin),\(margin),\(margin),1"
        return Subtitles.ass(cues.map(\.file), width: canvas.width, height: canvas.height, style: line)
    }

    /// Reads SRT, WebVTT or ASS. Throws on a timing line that isn't one.
    static func parse(_ text: String) throws -> [SubtitleCue] {
        do {
            return try Subtitles.parse(text).map {
                SubtitleCue(range: TimeRange(start: ms($0.start), end: ms($0.end)), text: $0.text)
            }
        } catch let error as ConvertError {
            throw FolioError(error.message)
        }
    }

    private static func ms(_ value: Int) -> Time { Time(value: Int64(value), timescale: 1000) }
}

nonisolated private extension SubtitleCue {
    var file: Subtitles.Cue {
        let ms = { (time: Time) in max(0, Int((time.seconds * 1000).rounded())) }
        return Subtitles.Cue(start: ms(range.start), end: ms(range.end), text: text)
    }
}
