# Video projects (FolioMedia/Timeline)

A timeline editor for `.folio-video` projects. A project is a small JSON file that refers to your media where it is; Folio never copies, moves or rewrites the originals. Every edit is one undo step, and the project autosaves and keeps Versions like any other Folio document.

## Opening

- **File › New › Folio Video Project** makes an empty project: 1080p, 30 fps, tracks V1 and A1.
- **Edit in Timeline** (⌥⌘E, or the button in the media inspector) opens the movie in front in a new project. The selection becomes the clip, and the viewer’s rotation, flips, speed and mute carry over (`TimelineHandoff`).
- Drop movies, sounds or pictures on the window, or use **Import Media…** (⌘I). Folio reads headers only (`MediaImport`): length, frame rate, size and whether there’s sound.

**Mounting:** `DocumentGroup(newDocument: { VideoProjectDocument() }) { TimelineEditorView(document: $0.document) }` with `.commands { TimelineCommands() }`. Projects are JSON, so the group is declared after Text & Code (SwiftUI picks the last matching group). The view sets `store.undoManager` from `@Environment(\.undoManager)`. Nothing loads before the window draws: filmstrips, waveforms and the first preview build in `.task`.

## Window

- **Toolbar:** undo and redo, the Select (A), Blade (B) and Trim (T) tools, snapping (N), split, marker, canvas shape, Title, Transition, Import and Export.
- **Media bin:** every source with its length and size. ＋ (or a double-click) inserts it at the playhead. Missing files show a Relink button; relinking one also relinks any other missing files found in the same folder, matched by size and date.
- **Transcript:** every word on the timeline, in order. Click a word to jump there, ⇧-click to extend, ⌘-click to toggle, then ⌫ or Cut to remove those words from the video. **Cut Silences** and **Cut Fillers** (“um”, “uh”, set-off “like”) do the same in one step.
- **Viewer:** the timeline as it renders, at half size, through the same render engine as export. A chip says when a clip asked for analysis that isn’t ready yet (it plays unprocessed until then).
- **Transport:** timecode, J/K/L, frame step, previous and next edit, and zoom.
- **Inspector:** Video (fit, blurred background, position, scale, rotation, opacity, crop, flips, transitions in and out), Color (look, eight adjustments, effects, LUTs), Audio (volume in dB, pan, fades, voice isolation, ducking, detach), Speed (presets, keep pitch, reverse, freeze frame), Text (title text, size, weight, color, box, shadow, outline, animation) and Captions. ◆ beside a slider adds or removes a keyframe at the playhead; once a value has keyframes, changing it sets one there. With nothing selected it shows the canvas, tracks and markers.
- **Timeline:** an AppKit view (`TimelineCanvas`) that draws its own lanes, so long projects stay fast while dragging. Visual tracks stack with the top layer first, then audio, then the caption lane. Clips show filmstrips or waveforms, a badge for speed, reverse and effects, and a red “Missing” label. Track headers toggle visibility (or mute) and lock.
- **Status bar:** selection, length, canvas, missing media, running analyses with progress and cancel, and the last export with Show in Finder.

## Editing

| Action | How |
| --- | --- |
| Move | Drag a clip. On V1 a drag reorders; on other tracks it lands on top of what’s there. Drag up or down to change track. |
| Trim | Drag a clip’s edge. Trims on V1 ripple the rest of the timeline. |
| Roll | Trim tool, drag the cut between two clips. |
| Slip / slide | Trim tool, drag a clip’s middle; hold ⌥ to slide. |
| Blade | Blade tool, click; or ⌘B at the playhead (the selection, or every track). |
| Snapping | Edges, markers, the playhead and zero pull within 8 pt. N toggles it; the guide line shows where it snapped. Esc during a drag puts everything back. |
| Zoom | ⌘= and ⌘−, ⇧Z to fit, pinch, or ⌘/⌥-scroll. |

All edits come from the model (`Timeline/Model/Edits.swift`), so they’re frame-exact and respect locked and sync-locked tracks. A drag is one undo step (`ProjectStore.beginGesture`).

## Keyboard

| Key | Action |
| --- | --- |
| Space, J / K / L | Play/pause, shuttle backward, stop, forward |
| ← / → | Previous / next frame |
| ↑ / ↓ | Previous / next clip |
| A, B, T | Select, Blade, Trim tool |
| N | Snapping |
| M, ⌥M | Marker, chapter marker |
| ⌫, ⇧⌫ | Delete (ripple), lift (leave a gap) |
| ⌘B | Split at playhead |
| ⌥[ / ⌥] | Trim start / end to playhead |
| ⌥F | Freeze frame |
| ⌘T, ⌃T | Cross dissolve, title |
| ⌃⇧S | Detach audio |
| ⌘C, ⌘X, ⌘V, ⌘D | Copy, cut, paste at the playhead, duplicate |
| ⇧⌘E | Export |

Plain keys are handled by the timeline (`TimelineKey`) and shown in the Timeline menu’s titles.

## Tools menu

Each tool works on the selected clips, or on every media clip on V1 when nothing is selected. It runs off the main thread as a status-bar chip, caches its result by file (`~/Library/Caches/app.folio/Analysis`), and lands as one undo step.

- **Auto Captions:** transcribes every source with sound on this Mac and lays cues over the timeline (`Transcriber`, `CueSplitter`). Running it again replaces the automatic cues.
- **Transcribe, Remove Silences, Remove Filler Words:** as in the transcript panel.
- **Detect Scenes:** splits clips where a new shot starts.
- **Add Beat Markers:** a marker on every beat of the selected (or first music) clip.
- **Normalize Loudness:** sets each clip’s volume to −14 LUFS.
- **Remove Background (People / Any Subject), Stabilize:** add the effect at once and make the masks or camera path in the background.
- **Blur Faces:** finds and follows faces and adds a blur that tracks them.
- **Isolate Voice, Reverse Clip:** render the cleaned sound or the reversed copy once; the preview swaps it in when ready.

## Captions

The Captions tab turns captions on and off, burns them in or not, sets position, size and word highlight, and edits each cue’s text. **Save SRT…** and **Save VTT…** write files; **Import SRT or VTT…** adds typed cues. Cues are stored in source time, so they follow every cut.

## Export

⇧⌘E opens the sheet: the nine delivery presets (YouTube 4K and 1080p, Reels/TikTok/Shorts, Instagram square and portrait, X, GIF, audio only, ProRes master) or Custom (codec, size, frame-rate cap, quality). Then:

- **Compress to a size:** Folio picks the bitrate so the file fits, and refuses with a clear message when it can’t.
- **Captions:** burned in, as a subtitle track, as an SRT file next to the movie, or none.
- **Chapters** from chapter markers.
- **Export at 9:16** (or the preset’s shape) when the canvas differs. The project keeps its own shape.

Progress shows in the sheet with Cancel. A cancelled or failed export leaves no file.

## Recording

**Timeline › Record** has three items. Each opens a small floating panel with the options, a three-second countdown, then a timer and **Stop**. The panel stays out of screen recordings. Every take is saved in `~/Movies/Folio Recordings/` (named like Screenshot names its files, for example “Voice-over 2026-11-28 at 14.03.22.caf”), added to the project as a new source, and put on the timeline at the playhead where you started, as one undo step.

- **Voice-over:** records the microphone to CAF while the project plays from the playhead, with a level meter. The take goes on the first audio track that’s empty there (or a new one), so nothing already edited moves. The microphone’s reported latency is trimmed from the start so the voice lines up with the picture.
- **Screen:** the system picker asks for a display or a window. Options: show the pointer, record system audio, record the microphone, and zoom in on clicks. The movie (HEVC) is inserted into the main storyline. A pointer log, `Name.cursor.json`, is saved next to it: positions in points inside the recorded area, top-left origin, seconds from the start, with clicks marked. **Zoom in on clicks** turns it into scale and position keyframes on the clip (ease in before a click, follow nearby clicks, hold, ease out).
- **Camera:** records the default camera and microphone. Over existing picture it becomes a round inset in the lower right on a new video track; on an empty timeline it’s the main picture.

If Folio isn’t allowed to use the microphone, camera or screen, the panel says so and names the place in System Settings › Privacy & Security to turn it on. Folio is not sandboxed, so no extra entitlement is needed for the Movies folder.

**Manual check** (CI can’t grant these permissions): from the bundled app, record a voice-over and check the meter moves, the clip lands on an audio track at the playhead and plays in sync; record a window with **Zoom in on clicks** and check the movie and its `.cursor.json` are in Movies › Folio Recordings and the clip zooms on clicks; record the camera over a clip and check the round inset; deny each permission in System Settings and check the message.

## For developers

- Code: `Sources/FolioMedia/Timeline/UI/`. `TimelineEditor` is the window’s state; every change goes through `perform` (one undo step) or `updateClips`.
- Pure logic is tested in `Tests/FolioMediaTests/TimelineUITests.swift`: zoom, lanes, hit testing, snapping, drag edits, the key map, word cuts, export options, the editor actions and undo, import and Edit in Timeline.
- Capture: `Sources/FolioMedia/Timeline/Capture/`. `TimelineEditor.enableRecording()` sets `onRecord`. File naming, the record state machine, latency, the pointer log and its smoothing, auto zoom and `Project.placeRecording` are tested in `Tests/FolioMediaTests/TimelineCaptureTests.swift`; the recorders themselves need hardware and are covered by the manual check above.
- In debug builds `FOLIO_VIDEO_DEMO=timeline|transcript|color|captions|export` fills an empty project for `scripts/snapshot.sh`; `FOLIO_VIDEO_DEMO_MEDIA=/path/movie.mov` uses that movie (without one the demo uses colour clips). Set `FOLIO_SNAPSHOT_DELAY=5` so the demo is in place before the picture is taken. The viewer’s video layer doesn’t show in these snapshots.
