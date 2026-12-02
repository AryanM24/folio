<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="brand/logo/folio-lockup-white.svg">
    <img src="brand/logo/folio-lockup.svg" width="240" alt="Folio">
  </picture>
</p>

<p align="center">
  One fold. Every file.<br>
  A native Mac app that opens, edits and converts PDFs, documents, spreadsheets, images, video, archives and code.<br>
  On-device, open source, and usable by your coding agent.
</p>

<p align="center">
  <a href="https://github.com/AryanM24/folio/releases/latest"><b>Download for Mac</b></a> ·
  <a href="#for-agents">For agents</a> ·
  <a href="docs/FORMATS.md">Formats</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="docs/ARCHITECTURE.md">Architecture</a> ·
  <a href="CONTRIBUTING.md">Contributing</a> ·
  <a href="brand/README.md">Brand</a>
</p>

<p align="center">
  <img src="docs/screenshots/workspace.png" alt="The Folio workspace: a sidebar of places, new-file tiles and recent files with previews">
</p>

<table>
  <tr>
    <td><img src="docs/screenshots/documents.png" alt="Document editor with a table, lists and an outline sidebar"></td>
    <td><img src="docs/screenshots/pdf.png" alt="PDF editor with page thumbnails and annotation toolbar"></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/spreadsheet-dark.png" alt="Spreadsheet editor in dark mode with formulas"></td>
    <td><img src="docs/screenshots/markdown.png" alt="Markdown editor with live preview"></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/image-dark.png" alt="Image editor with adjustment sliders in dark mode"></td>
    <td><img src="docs/screenshots/code-dark.png" alt="Swift source with syntax highlighting in dark mode"></td>
  </tr>
</table>

## Convert anything it opens

Select files and press ⇧⌘C, right-click in Finder and choose **Quick Actions › Convert with Folio**, or drop them on Folio in the menu bar. Pick a format and one of three qualities: **lossless**, **balanced** or **small**.

<p align="center">
  <img src="docs/screenshots/convert-panel.png" width="420" alt="The Convert panel: format chips, a Lossless, Balanced or Small control, a size limit and a strip-metadata switch">
  <img src="docs/screenshots/result-card.png" width="380" alt="A result card: Photo.heic, 18.9 MB to 4.1 MB, 78 % smaller, visually lossless, 0.4 s">
</p>

- **Lossless means checked.** Folio decodes what it wrote and compares pixels, audio samples, cells or text. If a format can't be lossless (HEIC, JPEG, AAC), it says so and suggests one that can, instead of quietly degrading.
- **Never bigger.** A compressed copy that isn't smaller is thrown away.
- **Never overwrites.** Results are new files next to the originals. Nothing is replaced or deleted.
- **The fast path first.** Changing a video's container copies the frames instead of re-encoding them. Batches run on every core. Video encodes on the media engine. A size limit (`--max-bytes 25MB`) picks the best quality that fits.
- **Every result is labelled**: size before and after, time taken, and whether it's lossless, visually lossless, smaller with some loss, or content only.

108 source formats, 1,041 conversion pairs:

| Family | Formats |
| --- | --- |
| PDF | PDF, Illustrator (PDF-compatible) |
| Documents | Word (docx, doc), RTF, RTFD, OpenDocument, HTML, web archive, Markdown, text, EPUB, mail (eml, mbox), PowerPoint (text) |
| Spreadsheets and data | Excel (xlsx, xls), ODS, CSV, TSV, JSON, JSON Lines, SQLite, iCalendar, vCard, GPX, KML, GeoJSON, plist, XML, TOML, JSON5 |
| Images | HEIC, PNG, JPEG, AVIF, TIFF, GIF, BMP, JPEG 2000, WebP, JPEG XL, camera RAW, PSD, ICO, ICNS, EXR, HDR, TGA, PBM, APNG, HEICS, SVG, DDS, EPS |
| Audio | AAC, Apple Lossless, FLAC, WAV, AIFF, MP3, Ogg, Opus, CAF, AC-3, W64, M4B, MIDI |
| Video and subtitles | MP4, MOV, M4V, MPEG-TS, MPEG, 3GP, DV, Matroska, WebM, ProRes; SRT, VTT, ASS |
| Archives | zip, tar, tar.gz, tar.bz2, tar.xz, gz, bz2, xz, 7z, ISO, cpio; RAR and XAR read only |
| Fonts and 3D | TTF, OTF, TTC, WOFF, WOFF2; USDZ, USDA, USDC, OBJ, STL, PLY, Alembic, glTF |

[docs/FORMATS.md](docs/FORMATS.md) lists every pair and which can be lossless. `folio formats --json` prints the same list.

### How fast

| Task | Folio | The usual way |
| --- | ---: | ---: |
| Convert 40 12-megapixel HEIC images to JPEG | **0.26 s** | 2.95 s (`sips`, one by one) |
| Shrink 10 s of 4K slow-motion video to share | **9.0 s** | 13.1 s (`avconvert`, HEVC 1080p) |
| Five minutes of audio, WAV to AAC | **1.0 s** | 1.2 s (`afconvert`) |

Apple M4, macOS 27, best of three. Reproduce with `make bench`.

## For agents

The app carries a `folio` command and a local [MCP](https://modelcontextprotocol.io) server, so Claude Code, Claude Desktop, Cursor, Codex, VS Code, Windsurf, Zed, Gemini CLI or opencode can convert, compress, preview and read your files with the same engine. Connect them from **Folio › Settings › Agents**, or:

```sh
claude mcp add folio -- /Applications/Folio.app/Contents/Helpers/folio mcp
```

Then just ask: *"Shrink the screenshots in docs/ so the PR stays under 10 MB."* Folio answers with each output's size, fidelity and verification as JSON. It has no delete, overwrite, shell or network tools, and it only touches folders you allow. See [docs/AGENTS.md](docs/AGENTS.md) for every tool, the CLI and the security model.

```sh
folio convert *.heic --to jpeg --quality balanced
folio convert talk.mov --to mp4 --max-bytes 25MB
folio extract contract.pdf --pages 1-5
folio inspect clip.mov
```

### Why not just…

- **…use Preview or Finder's Convert Image?** Three image formats, no batch quality control, no size target, no video, audio or documents.
- **…use `sips`, `textutil`, `afconvert` and `avconvert`?** Four tools with four flag styles. `textutil` can't write PDF, `avconvert` presets often make videos *bigger*, none of them checks the result, and they overwrite.
- **…let the agent write a script?** It usually starts with `pip install` or `brew install ffmpeg`, picks quality settings by guess, rarely checks the output, and writes a new script every time. Folio is one signed binary with tested recipes and a stable JSON contract.

## A home for your files

<p align="center">
  <img src="docs/screenshots/workspace-dark.png" alt="The Folio workspace in dark mode">
</p>

Folio opens to its **workspace**: start a new document, spreadsheet, note or PDF in one click, then pick up recent work across your Mac. Files stay ordinary files in folders you choose (new work goes to *~/Documents/Folio*); favorites are a Finder tag, so the star shows up in Finder too. Search, filter by kind, preview with Space, rename, move, share or trash with Undo, run tools on a selection, and press ⌘K for everything else.

## Works with Space

[Space](https://spacefs.com) mounts a cloud drive as a normal folder, and Folio treats it like one, carefully. Mounted drives show up in the sidebar and in ⌘K, and a file's menu has *Space Versions…* to preview, copy or restore an earlier version (it needs Space's `space` command). Since a Space mount streams whatever an app reads, Folio doesn't read files you didn't open: thumbnails are limited to what's on screen, and folders are watched by listing them, not by reading them. With no Space installed, none of this shows. iCloud Drive, Dropbox, Google Drive and OneDrive placeholders (files still in the cloud) get the same care.

## What it edits

| | |
| --- | --- |
| **[PDF](docs/editors/pdf.md)** | Annotate, sign, fill forms, recognize text in scans, and edit pages. Find and redact by pattern for real, add or remove passwords, stamp headers, footers and Bates numbers, compare two versions, and scan photos to a searchable PDF. |
| **[Documents](docs/editors/documents.md)** | Word (.docx), RTF, ODT and HTML, with styles, lists, tables, images, a page view, Find & Replace and Writing Tools. Export to EPUB. |
| **[Spreadsheets](docs/editors/spreadsheets.md)** | Excel (.xlsx), CSV, TSV and ODS, with nearly 50 functions, multiple sheets, formatting, sorting, charts and a clipboard that works with Numbers and Excel. Opens .xls, SQLite, calendars and contacts read-only. |
| **[Images](docs/editors/images.md)** | Layers with masks and 27 blend modes, curves, levels, HSL and LUTs, subject and sky selection, heal, remove, redact and upscale. Opens RAW, SVG, PSD and animations; saves layered PSD and keeps HDR. |
| **[Video](docs/editors/video.md)** | A multi-track timeline with blade, trim, roll, slip and slide, titles, transitions, color, keyframes, speed and audio mixing. Transcribe on your Mac and cut by deleting words, add captions, record voice-over, screen or camera, and export with presets for YouTube, Reels and TikTok, or to a file size. |
| **[Audio and video files](docs/editors/media.md)** | Playback, lossless trimming, audio extraction, frame grabs, waveforms, MIDI, and subtitles added or burned in. |
| **[Text and code](docs/editors/code.md)** | Syntax highlighting for 30+ languages, a live Markdown preview, JSON formatting, and the file's own encoding and line endings preserved. |
| **[LaTeX](docs/editors/latex.md)** | A native LaTeX editor with the PDF beside it, recompiled when you pause. Click either side to jump to the other (SyncTeX). Errors show at their lines in plain English with one-click fixes. Autocomplete for commands, environments, labels and citations from your .bib files, a visual equation editor, a table builder, equations from screenshots, and seven templates. Works offline with MacTeX, or with Tectonic set up in one click. |
| **[Archives](docs/editors/archives.md)** | Browse zip, 7z, tar, rar and iso without unpacking, preview entries with Space, drag them out, or extract. |

On macOS 26 with Apple Intelligence, PDFs and documents get [summaries and questions](docs/editors/intelligence.md), all on your Mac. Translation, tables from scans and 2× video upscaling run on device too.

Plus one-step **tools**: combine, split, rotate, number or watermark PDFs, cut out backgrounds, merge CSVs or videos, make GIFs and more. Run them from the workspace, from *File › Tools*, from Finder's *Quick Actions*, or through `folio run`.

For many files at once there's [batch rename](docs/WORKFLOWS.md) with a live preview, watched folders that convert, move or tag new files, and optional auto-optimize for copied images and screenshots. Every run can be undone.

## Built for the Mac

- **Never loses your work.** Folio saves about a second after you stop typing. Every save is atomic, and *File › Revert To* browses every earlier version.
- **Opens and quits in under a second.** That's a budget enforced by `make launch-time`, not a hope.
- **Uses Apple's own engines:** PDFKit, the Cocoa text system, Core Image, AVFoundation and Vision. Undo, Find, Services, tabs, full screen, iCloud Drive, Continuity Camera, dictation and dark mode work as they do everywhere else on your Mac.
- **Finder manners.** The workspace speaks Spotlight, Quick Look, Finder tags, the Trash and drag and drop, and every action has a menu item and a shortcut.
- **Plays well with your tools.** The menu-bar shelf picks up CleanShot X, Shottr and Vorssaint captures, `folio://` links open Folio from anywhere, and [Raycast script commands](integrations/raycast) convert, open and search with Folio.
- **Private by design.** No account and no analytics. Folio's own only network request is a daily check of GitHub for a new version, which sends nothing about you or your files. If you use the agent panel with a cloud model, your request and the open file go to the provider you chose, with your own key; with a local model (Ollama, LM Studio) nothing leaves your Mac.

## Install

Download `Folio.dmg` from the [latest release](https://github.com/AryanM24/folio/releases/latest), open it and drag Folio to Applications. It needs macOS 15 or later on Apple silicon. After that Folio keeps itself up to date: it checks once a day and installs new versions when you quit.

This build is signed with a Developer ID but isn't notarized yet, so the first time you open it macOS says it can't check it for malware. Open **System Settings › Privacy & Security**, scroll to the message about Folio and click **Open Anyway**. You only do this once. Or, in Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/Folio.app
```

## Build from source

Requirements: macOS 15 or later, and Swift 6.2 (Xcode 26 or the Command Line Tools).

```sh
git clone https://github.com/AryanM24/folio
cd folio
make run
```

| Command | |
| --- | --- |
| `make run` | Build `build/Folio.app` (debug) and open it |
| `make app` | Release build |
| `make test` | Run all test suites |
| `make launch-time` | Check the launch and quit budgets |
| `make bench` | Time conversions against `sips`, `afconvert` and `avconvert` |
| `make mcp-check` | Check the MCP server answers in under 100 ms |
| `scripts/snapshot.sh <files>` | Open files and save window screenshots to `build/snapshots/` |

No Xcode project is needed. Xcode users can open `Package.swift`.

## How it's built

Folio is a SwiftUI document-based app, with one Swift module per editor and a shared conversion engine:

```
Folio (app) ──┬─ FolioPDF      PDFKit
              ├─ FolioDocs     NSTextView: docx, rtf, odt, html
              ├─ FolioSheets   Formula engine, xlsx/csv/ods codecs, virtualized grid
              ├─ FolioImage    Core Image and Metal, layers, Vision
              ├─ FolioCode     TextKit, incremental tokenizers, Markdown
              ├─ FolioLaTeX    LaTeX editor, SyncTeX, TeX log parser, native math preview
              ├─ FolioMedia    AVFoundation, the video timeline
              ├─ FolioArchive  libarchive
              ├─ FolioPreview  Quick Look, 3D models
              ├─ FolioIntelligence  Foundation Models, Vision, Translation
              ├─ FolioKit      Shared types, tools, HeroUI design system
              └─ FolioAgent ── FolioConvert   The engine: ImageIO, PDFKit, AVFoundation, VideoToolbox
folio (CLI, MCP) ─┘                           and the editors' own codecs. No UI.
```

Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how saving, concurrency and tools work, [docs/DESIGN.md](docs/DESIGN.md) for the design system, [docs/editors/](docs/editors) for each editor, and [docs/WORKFLOWS.md](docs/WORKFLOWS.md) for batch rename and automation.

## Contributing

Issues and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Please report security issues privately; see [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). The visual design is a port of [HeroUI](https://heroui.com) (MIT).
