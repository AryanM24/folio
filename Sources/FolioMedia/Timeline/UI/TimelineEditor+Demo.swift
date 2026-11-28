#if DEBUG
    import Foundation

    extension TimelineEditor {
        /// Development aid for `scripts/snapshot.sh`: `FOLIO_VIDEO_DEMO=timeline|transcript|color|captions|export`
        /// fills the editor so each screen can be checked without a mouse. `FOLIO_VIDEO_DEMO_MEDIA`
        /// names a movie to use; without one the demo uses colour clips.
        func applyDemoStateIfRequested() {
            let env = ProcessInfo.processInfo.environment
            guard let demo = env["FOLIO_VIDEO_DEMO"] else { return }
            // SwiftUI may build the window's view twice; the second editor only takes the UI state.
            let fill = project.tracks.allSatisfy(\.clips.isEmpty)
            let url = env["FOLIO_VIDEO_DEMO_MEDIA"].map { URL(filePath: $0) }
            Task {
                if fill {
                    var source: MediaSource?
                    if let url { source = try? await MediaImport.source(for: url) }
                    perform("Demo") { p in try Self.fillDemo(&p, with: source) }
                } else {
                    try? await Task.sleep(for: .seconds(1))
                }
                selection = project.tracks[0].clips.dropFirst().first.map { [$0.id] } ?? []
                seek(to: Time(value: 3, timescale: 1))
                switch demo {
                case "transcript": binTab = .transcript
                case "color":
                    inspectorTab = .color
                    if let id = selection.first {
                        updateClips("Demo", [id]) {
                            $0.effects = [
                                Effect(.color(ColorAdjustments(exposure: 0.3, saturation: 1.3, temperature: 5600))), Effect(.vignette()),
                            ]
                        }
                    }
                case "captions": inspectorTab = .captions
                case "export": showsExport = true
                default: inspectorTab = .video
                }
            }
        }

        /// Three clips, a title, music, markers, a transcript and captions.
        static func fillDemo(_ p: inout Project, with media: MediaSource?) throws {
            let second = Time(value: 1, timescale: 1)
            var clips: [Clip] = []
            if let media {
                p.sources.append(media)
                let length = media.duration ?? second * 12
                for i in 0..<3 {
                    let start = Time(seconds: length.seconds * Double(i) / 3)
                    clips.append(
                        Clip(
                            source: media, range: TimeRange(start: start, duration: Time(seconds: length.seconds / 3)),
                            frameRate: p.frameRate))
                }
            } else {
                let colors = [
                    RGBA(red: 0.12, green: 0.36, blue: 0.62), RGBA(red: 0.75, green: 0.42, blue: 0.2),
                    RGBA(red: 0.2, green: 0.5, blue: 0.35),
                ]
                clips = colors.map { Clip(content: .color($0), duration: second * 4) }
            }
            let ids = try p.append(clips, track: p.tracks[0].id)
            if ids.count > 1 { _ = try p.setTransition(ClipTransition(kind: .dissolve, duration: second), on: ids[1], edge: .start) }
            let titles = p.addTrack(.title, name: "Titles")
            var title = Clip(content: .title(Title(text: "Morning in Lisbon")), duration: second * 3)
            title.start = second
            _ = try p.overwrite([title], at: second, track: titles)
            _ = p.addMarker(at: second * 4, name: "The tram", kind: .chapter)
            _ = p.addMarker(at: second * 8, name: "Fix the colour", kind: .todo)
            guard let media else { return }
            let text = "So this is the view from the top of the hill and um the tram goes all the way down to the river every morning"
            var words: [Word] = []
            var t = 0.3
            for w in text.split(separator: " ") {
                words.append(Word(text: String(w), range: TimeRange(start: Time(seconds: t), duration: Time(seconds: 0.32))))
                t += 0.4
            }
            let transcript = Transcript(sourceID: media.id, locale: "en-US", words: words)
            p.setTranscript(transcript)
            var track = CaptionTrack()
            track.cues = CueSplitter.cues(for: transcript)
            p.captions = [track]
        }
    }
#endif
