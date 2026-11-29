# Capturing the Folio frames

macOS did not allow screen recording for the agent's process (Screen Recording permission was not granted), so the
frames are the app's own drawing instead: a throwaway Swift Testing suite (`HeroFramesTests.swift.txt`) hosts the real
views (`WorkspaceWindow`, `CommandPalette` via the workspace, `ShelfView`, `ConvertPanel`, `ResultCardView`,
`TimelineEditorView`) in titled `NSWindow`s and writes each state with `cacheDisplay` at 2x, the same way
`Sources/Folio/WindowSnapshots.swift` and `Tests/FolioTests/WorkflowSnapshotTests.swift` do. Real work happens
between states: the HEIC conversion runs through `Engine.run`, Combine PDFs runs the real `pdf.combine` tool, and the
agent shot runs the real `folio pdf` CLI (its output line is `media/ui/agent-cli.txt`).

To regenerate:

1. Build a demo library in a scratch folder: `folio pdf` the Markdown files here into PDFs, add the fixtures
   `build/fixtures/sales.csv` and `memo.docx`, and render the photos with `node capture/demo-photos.mjs`.
2. Copy `HeroFramesTests.swift.txt` to `Tests/FolioTests/HeroFramesTests.swift`, build with `make test`'s flags, and run
   `capture/run-frames.sh.txt` (sets `FOLIO_LIBRARY_DIR` so nothing outside the demo library is listed). Delete the
   test file afterwards.
3. The video editor's viewer is a Metal layer that `cacheDisplay` can't draw; fill it from the saved project with
   `folio video preview` and overlay it at the viewer's rect (600,184 at 2x, 1616×910).
4. Copy the PNGs to `media/ui/`, then `node scripts/sound-design.mjs && node scripts/mix.mjs &&
   node scripts/render.mjs --scale 1 --jobs 2`, then encode for the web:
   `ffmpeg -framerate 30 -i output/frames/1/f%06d.jpg -i output/mix.wav -map 0:v -map 1:a -c:v libx264 -preset slow -crf 20
   -profile:v high -pix_fmt yuv420p -c:a aac -b:a 160k -movflags +faststart -t 32.5 ../../../site/assets/hero-demo.mp4`.
   Poster: `node scripts/stills.mjs --scale 1 --at 1.5 --dir output/poster`, then `cwebp -q 86` to
   `site/assets/hero-demo-poster.webp`.
