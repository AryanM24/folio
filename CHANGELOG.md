# Changelog

All notable changes are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.3.0] - 2026-12-02

### Added
- **Agent panel.** Every editor has a sparkles button (and View › Agent, ⇧⌘A) that opens a side panel where you ask Folio to work on the open file: summarize it, fix it, rewrite it, fill it in. It's a Mastra agent that runs on your Mac with your own Node, with no Folio server: use your own API key (Anthropic, OpenAI, Google, OpenRouter, kept in your Keychain), a local model (Ollama, LM Studio), or hand the task to your Claude Code, Codex or Gemini CLI. It reads and edits text files directly and uses every `folio_*` tool for Word, Excel, PDF and image files. Folio saves before each request, reloads the file after, and **Undo** puts it back.
- **Google Drive.** With Google Drive for desktop signed in, My Drive and Shared drives show in the sidebar. Google Docs, Sheets and Slides open on the web, and **Copy to Google Drive** in the file menu puts files in Drive.
- **Folio stays in the menu bar.** Close the last window and Folio leaves the Dock and ⌘-Tab but keeps running in the menu bar. Open a window and it's back. **Open at Login** starts it there.
- **A richer menu bar panel**: what Folio is doing, quick Convert, Compress, Make PDF and Tools, files to open again, and Settings and Quit in one menu.

### Changed
- **Tabs sit in the title bar.** The traffic lights, Home, your pages and your files share one row, and an editor's own toolbar keeps the right side. Tabs are as wide as their names.
- **Home is always open, and the sidebar opens tabs.** Recent, Favorites, Tools, folders and Settings each open in a tab beside Home, so Home stays as you left it. ⌘W closes the page tab in front.
- **+ opens a menu**: a new document, spreadsheet, text, Markdown, LaTeX, PDF or video, or Open File….

## [0.2.9] - 2026-11-30

### Changed
- **Tabs look like browser tabs.** Rounded top corners, short dividers between tabs, and the selected tab takes the page's color so it opens into the page.
- **Home is a tab like the others**, with its name, and it's always there with + next to it, even when no file is open.

### Fixed
- Opening a file or switching tabs no longer zooms open like a new window.

## [0.2.8] - 2026-11-30

### Changed
- **Folio draws its own tab strip, Figma-style.** Home is a house icon at the start, each file shows its icon and name, unsaved files show a dot, and + goes Home. It replaces the standard macOS tab bar, sits at the same height on every tab, and matches Folio's look in light and dark.
- Switch tabs with ⇧⌘] and ⇧⌘[, or from the Window menu. Right-click a tab to close it or move it to a window of its own.

## [0.2.7] - 2026-11-30

### Changed
- **One window, with tabs.** Files open as tabs next to a Home tab (the workspace) instead of in windows of their own, so the file browser and everything you're editing stay together. The + in the tab bar goes Home. A tab can still be dragged out into its own window.
- **No back and forward buttons in the workspace header.** ⌘[ and ⌘] still go back and forward from the Go menu.
- Motion follows one set of timings everywhere, opens a beat slower than it closes, and turns off with Reduce Motion. Hovers and selections that used to pop now ease.
- Spacing in the workspace, Settings, ⌘K and the shelf sits on one grid, and small click targets are bigger.

### Added
- **Start a video from Home.** *Start something* has a Video tile that opens an empty timeline. It’s also in *File › New in Library* and ⌘K (“New Video”).

### Fixed
- A spreadsheet formula, JSON or TOML file nested thousands of levels deep no longer crashes Folio. Formulas past Excel's own limits (8,192 characters, 64 levels) show a syntax error.
- `folio_find` and `archive.create` no longer reach into off-limits folders (`~/.ssh`, `~/Library` and the rest) below a folder they were allowed to read.
- Redacting a PDF also removes the matched text from its title, author, subject, keywords and bookmarks.
- An XLSX or ODS file that lies about its size inside the zip can't inflate past the size cap.
- A LaTeX compile, Space command or agent process that won't stop on time is now force-quit, so a timeout always ends the call.
- A failed update no longer leaves a downloaded copy of the app behind, and the update unzip no longer ties up a worker thread.
- AI-generated media downloads stop at the size cap while they download, not after.
- Job titles shared with the menu-bar shelf no longer include file names, since other apps on the Mac can see them.
- Searching big folders with `folio_find` runs off Folio's worker threads and stops promptly when cancelled. A cancelled agent request can no longer clobber a newer one with the same id.
- Loading a LUT in the image editor no longer freezes the window, and very large LUT files are refused.
- The MCP server's instructions now say plainly that `folio_rename` and `folio_space restore` change files when `dry_run` is false.


## [0.2.6] - 2026-11-29

### Added
- **Works with Space** (spacefs.com, a cloud drive that mounts as a folder). Mounted drives appear in a sidebar section and in ⌘K ("Go to <drive>"), and Settings › General shows whether Space is detected, who is signed in and the mounted drives. *Space Versions…* in a file's menu lists its versions from `space history`, with Preview, Save a Copy and Restore This Version. Because a Space mount streams what an app reads, Folio makes thumbnails there only for files that stay on screen, with a small budget per folder, previews a file only after the selection settles, and watches Space folders by polling file metadata. Everything stays out of the way when Space isn't installed.
- **More agent apps in `folio connect` and Settings › Agents:** VS Code (`servers` in its user `mcp.json`), Windsurf, Zed, Gemini CLI and opencode, next to Claude Code, Claude Desktop, Cursor and Codex. Zed settings with comments are never rewritten; Folio shows the snippet to paste instead.
- **iCloud Drive, Dropbox, Google Drive and OneDrive placeholders** get the same care as Space: a file whose bytes are still in the cloud gets a thumbnail only if it stays on screen, within the per-folder budget, and Quick Look waits for the selection to settle, so scrolling a folder doesn't download it.
- **CleanShot X and Shottr captures in the menu-bar shelf**, found by their default file names and tagged like Vorssaint's, with an *Open CleanShot* / *Open Shottr* item when the app is installed.
- **Raycast script commands** in `integrations/raycast`: *Convert with Folio* (Finder selection, optional target format), *Open in Folio* and *Search Folio*. They open `folio://` links, so Folio still asks before doing anything.

## [0.2.5] - 2026-11-29

### Added
- **A pro video editor, built to match Palmier Pro:**
  - **Timeline:** insert and overwrite edits, ripple delete over ranges, moving clips across tracks, snapshots with history, several timelines per project, layout presets (split, picture-in-picture, sidebar, grid), markers, and multicam synced by timecode or audio.
  - **Clips:** speed ramps, keyframes with easing for volume, opacity, position, scale, rotation, crop and blur, blend modes, copy clip settings, and swapping a clip's media.
  - **Color and effects:** wheels, curves, hue curves, LUTs, scopes, matching a shot to a reference, blur, sharpen, noise reduction, chroma and luma keys, stylized effects, and masks that follow a subject.
  - **Text and audio:** styled text with animation, caption presets, and SRT, VTT and ASS import. Filler-word and silence removal, beat detection, on-device speech cleanup and text to speech.
  - **Library:** search footage by what's on screen or what's said, a shared assets library, and saved edit recipes.
  - **On-device AI:** reframe for vertical or square, upscaling and frame interpolation.
  - **Cloud AI (opt-in, off by default, with your own API keys):** image, video and audio generation, lip sync, AI transitions and AI edits. Media is only sent off your Mac when you turn this on.
  - **Export:** H.264, HEVC and ProRes, HDR, an export queue, Premiere XML, FCPXML for Final Cut Pro and DaVinci Resolve, and a self-contained project package.
  - **Agents:** dozens of new `folio_video_*` tools.
- **Agent chat in the video editor.** A side panel (toolbar sparkles button, ⌥⌘A) runs your own Claude Code or Codex command with Folio's tools, streams its messages and tool calls, resumes the session for follow-ups, and has a Stop button, @-mentions of media and clips, and "Add range to chat" for the ruler selection. The project is saved before each turn and reloaded after it (⌘Z undoes). Folio sends nothing itself; the command you chose does its own networking.
- Batch video ops for agents: `add_clips`, `ripple_delete_ranges`, `split_clips`, `move_clips` and `sync_clips`; `folio_video_project` can `list` projects in a folder and `describe` a window of the timeline. docs/AGENTS.md maps every Palmier Pro tool to its Folio equivalent.
- **A LaTeX editor.** Open or create `.tex` files (*New › LaTeX*, ⌘K) and write with the compiled PDF beside the source:
  - it recompiles when you pause typing, with the TeX on your Mac (MacTeX or BasicTeX through latexmk), or Tectonic, which Folio sets up in one click after asking;
  - SyncTeX both ways: double-click the PDF to jump to the source, ⇧⌘J to find the caret's line in the PDF;
  - errors and warnings appear at their lines in plain English, with one-click fixes for the common ones (a missing package, a misspelled command, a broken reference, an unclosed environment);
  - autocomplete for commands, environments, `\ref` labels and `\cite` keys from your `.bib` files, with snippets you Tab through;
  - an outline, the project's files (`\input` and `\include`), folding of sections and environments, `\begin`/`\end` matching and spell check that skips commands and math;
  - a preview of the math under the pointer before the compile finishes, a visual equation editor with a symbol palette, a table builder, and equations read from a screenshot on your Mac;
  - templates for articles, reports, theses, Beamer slides, letters, CVs and homework, a word count that skips commands, and every earlier version in *File › Revert To*.
- `folio_latex` and `folio latex`: agents compile a document and get its errors and warnings back as data with lines and fixes, or check references and environments without compiling. It's available in `folio_batch` and `folio_script` too.

## [0.2.4] - 2026-11-29

### Added
- **Smart clipboard actions in the menu bar.** The shelf looks at what you copied and offers the right actions:
  - images: optimize, save as PNG, JPEG or HEIC, or copy the text in them;
  - copied files: convert, or make a PDF of images;
  - text: save as a designed PDF;
  - PDFs: save or compress.
- **Recent captures in the menu bar:** your latest screenshots and screen recordings with one-click optimize, copy text, compress, make GIF, convert and drag out. Captures saved by Vorssaint get a tag.
- **Live progress in the menu bar icon** for conversions, tools, update downloads and jobs that agents run through Folio, with Cancel for Folio's own jobs.
- **⌃⌥⌘C converts the files selected in Finder** from any app. Turn it off in Settings › Automations. The first time, macOS asks to let Folio see Finder's selection.
- **`folio://` links**, so Vorssaint, Shortcuts, Raycast or any script can hand files to Folio: `convert`, `open`, `tool` and `search`. A link never runs anything on its own: Folio shows the Convert panel or asks before running a tool. Links accept only files on local disks.

## [0.2.3] - 2026-11-29

### Added
- Five MCP tools so agents don't have to write file-handling code: `folio_sheet` (read spreadsheets as typed JSON with computed formulas, write cells, formulas and rows to a new file), `folio_find` (find files by kind, size and date, and group duplicates), `folio_pdf_form` (list, fill and flatten PDF form fields), `folio_docx_fill` (find and replace or fill placeholders in Word and PowerPoint files without losing formatting) and `folio_diff` (compare any two files Folio can read).
- `folio_batch`: up to 200 tool calls in one request, run in parallel, with results in order.
- `folio_script` (code mode): agents write TypeScript or JavaScript against a typed `folio.*` API that runs on the Mac, and only the script's return value comes back to the agent. `folio script file.ts` runs the same scripts from Terminal.
- Agents can make designed PDFs from Markdown with `folio_make_pdf` and `folio pdf`, in about 20–35 ms per call once the server is running, with report, memo, letter, résumé and invoice themes. **Markdown to PDF** and the Markdown editor's export use the same renderer.
- Agents can edit video end to end with six `folio_video_*` tools: probe, analyze (transcript, silences, shots, loudness), batched edits, Apple Log to Rec.709, a real grade and LUTs, effects, audio EQ and −14 LUFS loudness, captions, and a hardware-encoded render with progress and cancel.
- `folio call <tool> '<json>'` runs any MCP tool from Terminal.
- Every MCP call reports its server time in `_meta["folio/duration_ms"]`.

### Changed
- Agent tool descriptions now say which code each tool replaces, so agents pick Folio over writing a script.

## [0.2.2] - 2026-11-29

### Changed
- Settings live in the workspace now, not a separate window. Click **Settings** at the bottom of the sidebar or press ⌘,: the sidebar turns into a list of panes (General, Text & Code, Automations, Agents, About & Updates) with **Back to app** at the top.
- Automations moved into Settings › Automations, next to the clipboard hotkey.
- Search is the ⌘K menu. The search box in the toolbar (and ⌘F) opens it. It searches files you've used, files anywhere in your home folder by name, actions, every tool, every setting and your folders, and can filter the current folder.
- The file grid no longer re-sorts every file when you click one, so selecting in big folders is faster.

### Added
- PDF tools: **Extract Pages** (for example 1-3, 7) and **Remove Blank Pages**.
- Image tools: **Rotate or Flip Images** and **Make App Icon** (a .icns in every size).
- Text tools: **Minify JSON** and **Checksum (SHA-256)**, which writes a file in the same format as `shasum -a 256`.

## [0.2.1] - 2026-11-29

### Added
- Automatic updates. Once a day Folio checks GitHub for a new release, downloads it, checks the checksum and the Developer ID signature, and installs it when you quit. **Folio › Check for Updates…** checks now, and **Restart to Update** installs right away. Turn it off in Settings › General.

If you have 0.2.0, download 0.2.1 by hand once; after that Folio updates itself.

## [0.2.0] - 2026-11-29

0.2.0 adds a video editor, a layered image editor, more PDF tools, conversions for 108 source formats, folder automation and on-device AI. Work that was planned as 0.3 ships here too, so there is no separate 0.3.

### Video editor
- `.folio-video` projects: a timeline that points at your media where it is and never copies or rewrites it. Every edit is one undo step, with autosave and Versions.
- Tools: a multi-track timeline with blade, trim, roll, slip, slide and snapping. Clips show filmstrips and waveforms, and there are markers and chapter markers.
- Viewer and inspector: J/K/L and frame step. The inspector has transform, crop, keyframes, color looks, LUTs and effects, volume, pan, fades, voice isolation and ducking, speed, reverse and freeze frame, titles and transitions.
- Transcription: transcribe on your Mac and cut by deleting words, or cut silences and filler words in one step.
- Captions: automatic captions, SRT and VTT import and export, burned in or as a subtitle track.
- Tools menu: detect scenes, beat markers, normalize loudness to −14 LUFS, remove background, stabilize, blur faces.
- Export: nine delivery presets (YouTube, Reels/TikTok/Shorts, Instagram, X, GIF, audio only, ProRes master) or custom settings. You can also compress to a file size and add chapters.
- Recording: record a voice-over, the screen (with a pointer log and optional zoom on clicks) or the camera straight onto the timeline. Takes are saved in `~/Movies/Folio Recordings/`.
- **Edit in Timeline** (⌥⌘E) opens the movie in front as a project.
- Recording lets you pick the camera and microphone and record part of the screen. A take whose window closed is added the next time its project opens.

### Image editor
- Canvas: a Metal canvas that zooms around the pointer, shows a pixel grid past 800 % and uses EDR on screens that support it.
- Workspace: a 12-tool rail, a context bar, rulers and guides, and Image, Layer, Select and Filter menus.
- Layers: pixel, text, shape, fill, gradient, paint, adjustment and retouch layers, groups, clipping masks and layer masks. All 27 blend modes match Photoshop. Drop shadow, stroke and outer glow are layer effects.
- Selections: rectangle, ellipse, lasso, magic wand, color range, subject, people and sky, with refine edge, feather and saved selections.
- Tone: curves, levels, HSL, color balance, a channel mixer, white balance with an eyedropper, `.cube` and `.3dl` LUTs, a live histogram and saved presets.
- Retouch: clone, heal, spot heal, remove, blur, pixelate, redact, red-eye and upscale 2×. Auto-redact covers faces, text and barcodes. A redaction is always an opaque fill, and Folio keeps no edit history behind it.
- Files and export: `.folioimage` packages, camera RAW, SVG, and animated GIF, APNG, HEICS and WebP. Edits apply to every frame. Layered PSD export. HDR gain maps and PQ/HLG are kept on save.
- The export popover has a target file size and a batch option. New agent tools: `image.export` and `image.applyPreset`.
- Tablet pressure for the brush, a non-destructive eraser on pixel layers, RAW develop sliders and a Keep HDR switch. Crop can grow the canvas, layers follow a perspective correction, and an edited SVG can be redrawn at a new size.

### PDF
- Passwords: locked PDFs open behind a password prompt. **Protect with Password** and **Remove Password** save verified copies (`pdf.protect`, `pdf.unlock`).
- Find and redact: emails, phone numbers, dates, addresses, links, SSNs, card numbers or a custom pattern, reviewed in a list before applying (`pdf.redact`). Folio checks the output and fails if any matched text is still there.
- Headers, footers and Bates numbering across several files as one set (`pdf.stamp`).
- **Compare with…**: shows word changes and changed pages, and can export a marked-up copy (`pdf.compare`).
- Scan photos to a searchable PDF with perspective correction (`pdf.scan`). Recognize Text now handles sideways and upside-down pages.
- `.ai` files open in the PDF editor.
- Remove Password keeps the table of contents and asks for the owner password when needed. Compare lines up inserted and removed pages.

### Formats
- `FolioConvert`, a shared conversion engine, has three qualities: lossless, balanced and small.
  - It verifies lossless results and discards compressed copies that aren't smaller.
  - It never overwrites the original.
  - Every result reports its size, time and fidelity.
- 108 source formats and 1,041 conversion pairs, listed in [docs/FORMATS.md](docs/FORMATS.md).
- Images: PSD, EXR, TGA, PBM, APNG, HEICS, ICO and ICNS targets, RAW, HDR and DDS sources, and SVG to vector PDF.
- 3D: USDZ, OBJ, STL, PLY, Alembic and glTF.
- Audio: Ogg, Opus, CAF, AC-3, M4B and MIDI.
- Video:
  - MPEG-TS, MPEG, 3GP and DV sources, and 3GP and ProRes targets.
  - Matroska and WebM remux losslessly to MP4.
  - Subtitles convert between SRT, VTT and ASS, and can be added to a video or burned in.
- Documents: EPUB in and out, mail (`.eml`, `.mbox`), PowerPoint text, RTFD and web archives.
- Data:
  - Legacy `.xls`, SQLite, JSON Lines, iCalendar, vCard, GPX, KML and GeoJSON as tables.
  - plist, XML, TOML and JSON5 to and from JSON.
- Fonts: TTF, OTF, TTC, WOFF and WOFF2, with a font window that previews and installs them.
- Archives: zip, tar (gz, bz2, xz), 7z, ISO, cpio and XAR, with RAR read only.
  - The Archive window lists, previews, drags out and extracts entries.
  - The Preview window shows anything Quick Look can, plus 3D models.
- 13 new syntax grammars: LaTeX, Dockerfile, Makefile, Lua, R, Dart, Scala, Perl, Objective-C, GraphQL, Protobuf, HCL and diff.
- xls, SQLite, ics and vcf open in the sheet editor read-only and save as a copy.

### Workflow
- Converting files:
  - The Convert panel opens with ⇧⌘C, from the context menu, from ⌘K or with an ⌥-drop on the Dock icon.
  - The Finder Quick Actions are *Convert with Folio…* and *Compress with Folio*.
  - A menu-bar drop shelf.
  - A result card you can drag, copy, open or undo.
- Batch rename with tokens, find and replace (plain or regex), a live preview that skips taken names, and one Undo for the whole batch.
- Watched folders with rules. When a new file matches a rule (kind, extension, name, size, age, tag), Folio runs a tool, moves it, tags it or puts it in the Trash.
  - Each run can be undone from the Automations view.
  - Rules run while Folio or its menu-bar shelf is open.
- Auto-optimize for copied images and new screenshots in the menu-bar shelf and Settings, off by default, with an optional ⌃⌥⌘O hotkey.
- Rule actions can set each tool's options, and rule edits are on Edit › Undo.
- `media.merge` joins videos or sounds, losslessly when the formats match.

### On-device AI
- Everything in this section runs on your Mac, and nothing is uploaded.
- Summaries with key points, dates, people and amounts, plus questions about a PDF or document. Needs macOS 26 with Apple Intelligence.
- Name suggestions in the batch rename sheet. Needs macOS 26 with Apple Intelligence.
- Translate documents, PDFs and subtitles, keeping timings and styles. The editors' Translate panel works on macOS 15. Tools and agents need macOS 26, with the languages downloaded.
- Tables in scans and photos become spreadsheets (`sheets.fromScan`). On macOS 26, `folio_extract` returns Markdown with real tables for scanned PDFs.
- Upscale video 2× with VideoToolbox super resolution on macOS 26. Earlier systems fall back to Lanczos, and the result is labelled "not AI".

### Agents and CLI
- `folio` is a command-line tool and local MCP server bundled at `Folio.app/Contents/Helpers/folio`.
  - Commands: `convert`, `inspect`, `extract`, `preview`, `run`, `formats`, `tools`, `rename`, `mcp`, `connect` and `install`.
  - MCP tools: `folio_inspect`, `folio_convert`, `folio_run`, `folio_extract`, `folio_preview`, `folio_formats` and `folio_rename`.
- *Settings › Agents* connects Claude Code, Claude Desktop, Cursor and Codex in one click. The repository is also a Claude Code plugin marketplace.
- New tools for `folio run` and MCP: the PDF, archive, image, merge, translate, scan and upscale tools above.
  - Tools can return a JSON report for dry runs.
  - Passwords are never arguments. The CLI reads them from `--password-stdin` or `FOLIO_PASSWORD`.
- `make bench`, `make mcp-check` and `make site-data`. `make site-data` now also writes `docs/FORMATS.md`.
- A redesigned landing page.

### Fixed
- Video compression no longer uses export presets that could make files several times larger than the source.
- Exports no longer crash or fail with "This Mac can't encode" when the hardware encoder is busy. Folio drops the settings the software encoder refuses.
- A media pump that finished before its wait was registered no longer hangs a conversion. A failed media writer can't hang one either.
- HTML import no longer doubles list markers on macOS 26, and Markdown export escapes `<`.
- Copying AAC out of MKV and WebM is exact on macOS 26, which added priming packets of its own. Lossless checks now compare the samples the file stores.
- Reading XAR and `.pkg` archives no longer corrupts every file after the first.
- MKV and WebM keep their pixel aspect ratio, trim Opus padding and handle reordering anywhere in the file; Vorbis to MP4 keeps the video as is.
- AAC encodes at low sample rates, adding subtitles keeps a movie's own subtitle and chapter tracks, and burned-in captions respect rotation.
- EPUB export keeps images and EPUB import applies the book's own stylesheets. Translation keeps bold and italic. xls formulas, VTIMEZONE rules and plist key order come through.
- Upscale falls back to the standard method when the super-resolution scaler fails, and Hard Mix is exact at the threshold.
- A cancelled or failed conversion can no longer crash in the media reader.

### Security
- The MCP server only reads and writes inside allowed folders, resolved with realpath and compared by path component. It always refuses `~/Library`, `~/.ssh` and other sensitive locations.
- Converting HTML never touches the network. Folio sanitizes it with an allowlist and loads it behind a Content-Security-Policy.
- Archive extraction:
  - Skips absolute and `..` paths.
  - Only makes links that stay inside the destination.
  - Writes with `O_NOFOLLOW`.
  - Caps the number of entries and bytes against archive bombs.
  - The Archive window's temporary copies can no longer escape their scratch folder.
- XML parsing refuses external entities.
- SQLite files open read-only and immutable.
- Spreadsheets made from scans can't contain live formulas. Folio defuses cells starting with `=`, `+`, `-` or `@`. CSV converted from contacts, calendars, databases and other untrusted sources is defused the same way.
- Redaction checks fail closed: a missing page or leftover matched text refuses the save.
- Stylesheets in EPUBs and HTML can't break out into markup or load anything remote.
- Crafted MKV files can't overflow the aspect-ratio maths or use up memory with floods of empty frames or tracks.
- Agents can't read `~/.netrc`, `~/.git-credentials`, `~/.npmrc`, `~/.pypirc` or shell history.

## [0.1.0] - 2026-11-26

### Added
- Native macOS app built with Swift 6.2, SwiftUI and AppKit, with one editor module per file type: PDF, documents, spreadsheets, images, text and code, audio and video.
- The Folio workspace, the app's home window: a sidebar of Home, Recent, Favorites, Tools, the library folder (~/Documents/Folio) and added locations; one-click new files saved straight into the library; Recent from Open Recent and Spotlight; favorites as a Finder tag; live folder views with Quick Look thumbnails, search, kind filters, sorting and grid or list; Finder-style selection, Quick Look, rename, duplicate, move, share, Move to Trash with Undo, drag and drop; a ⌘K command palette and a Go menu.
- File tools in the workspace's Tools view, in each file's context menu, under *File › Tools*, and as Finder Quick Actions.
- Autosave about a second after each edit, with Versions history.
- A SwiftUI port of the HeroUI v3 design system (`FolioKit/Design`).
- Landing page in `site/`.

### Removed
- The earlier browser-based editor. Folio is now a Mac app.

[Unreleased]: https://github.com/AryanM24/folio/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/AryanM24/folio/compare/v0.2.9...v0.3.0
[0.2.9]: https://github.com/AryanM24/folio/compare/v0.2.8...v0.2.9
[0.2.8]: https://github.com/AryanM24/folio/compare/v0.2.7...v0.2.8
[0.2.7]: https://github.com/AryanM24/folio/compare/v0.2.6...v0.2.7
[0.2.6]: https://github.com/AryanM24/folio/compare/v0.2.5...v0.2.6
[0.2.5]: https://github.com/AryanM24/folio/compare/v0.2.4...v0.2.5
[0.2.4]: https://github.com/AryanM24/folio/compare/v0.2.3...v0.2.4
[0.2.3]: https://github.com/AryanM24/folio/compare/v0.2.2...v0.2.3
[0.2.2]: https://github.com/AryanM24/folio/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/AryanM24/folio/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/AryanM24/folio/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/AryanM24/folio/releases/tag/v0.1.0
