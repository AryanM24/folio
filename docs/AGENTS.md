# Folio for agents

Folio ships a command-line tool and a local MCP server in one binary, `folio`, inside the app at `Folio.app/Contents/Helpers/folio`. Agents such as Claude Code, Claude Desktop, Cursor and Codex can use it to convert, compress, preview and read files on your Mac. Everything runs in-process with the system's own engines: no installs, no network, and the Folio app doesn't need to be open.

Code: `Sources/FolioAgent/` (shared by the CLI, the MCP server and the app's Settings), `Sources/FolioCLI/main.swift` (entry point), `Sources/Folio/Settings/AgentsSettings.swift` (the Settings pane).

## Set up

The easiest way is **Folio › Settings › Agents**, which has a Connect button per client. It shows what will change and asks before changing anything. The same thing from Terminal:

```sh
F=/Applications/Folio.app/Contents/Helpers/folio
$F connect claude           # Claude Code: runs `claude mcp add --scope user folio -- $F mcp`
$F connect claude-desktop   # merges mcpServers.folio into claude_desktop_config.json
$F connect cursor           # merges mcpServers.folio into ~/.cursor/mcp.json
$F connect codex            # runs `codex mcp add`, or appends [mcp_servers.folio] to ~/.codex/config.toml
$F connect vscode           # merges servers.folio (type stdio) into VS Code's user mcp.json
$F connect windsurf         # merges mcpServers.folio into ~/.codeium/windsurf/mcp_config.json
$F connect zed              # context_servers.folio in ~/.config/zed/settings.json (prints a snippet if it has comments)
$F connect gemini           # merges mcpServers.folio into ~/.gemini/settings.json
$F connect opencode         # merges mcp.folio (type local) into ~/.config/opencode/opencode.json
$F connect cursor --print   # show the change without making it
$F install                  # link ~/.local/bin/folio so `folio` works in Terminal
```

JSON edits change only the `folio` entry, keep a `.folio-backup` copy and are written atomically. Restart the client afterwards.

**Claude Code plugin.** The repository is also a plugin marketplace. The plugin adds the server (expecting Folio in `/Applications`) and a short skill on when to use it:

```
/plugin marketplace add AryanM24/folio
/plugin install folio@folio
```

**Any other client.** Register a stdio server with the absolute path: command `/Applications/Folio.app/Contents/Helpers/folio`, args `["mcp"]`. GUI apps don't inherit your shell's `PATH`, so a bare `folio` won't work there. Keep Folio in Applications: a copy run from Downloads gets a random, temporary path.

## MCP tools

The server speaks MCP `2025-11-25` (and accepts `2025-06-18` and `2025-03-26`) over newline-delimited JSON-RPC on stdin/stdout. It answers `initialize` in about 25 ms (`make mcp-check`). Every tool has an `outputSchema`, returns `structuredContent` plus a text block, and is annotated `destructiveHint: false`. Long calls send `notifications/progress` when the request carries `_meta.progressToken`, and `notifications/cancelled` stops a call.

| Tool | Does | Read-only |
|---|---|---|
| `folio_inspect` | What each file is, its key facts, every format it can become (with fidelity) and the `folio_run` tools that accept it | yes |
| `folio_convert` | Convert or compress files; batch up to 500 | no |
| `folio_run` | Run a catalog tool: combine, split, rotate, number or watermark PDFs; resize, cut out or strip images; merge CSVs; merge videos or sounds; make GIFs; format JSON… | no |
| `folio_extract` | A document, PDF or spreadsheet as Markdown or text, paginated | yes |
| `folio_preview` | A PNG (≤ 768 px) of a PDF page, image, video frame or document | yes |
| `folio_formats` | Every supported pair, the quality levels and the tool ids | yes |
| `folio_rename` | Batch-rename files in place with tokens; a dry run unless `dry_run` is false | no |
| `folio_video_probe` | Codec, size, frame rate, bit depth, colour (Apple Log, HDR) and sound of media files | yes |
| `folio_video_analyze` | Shots, silences, loudness, an on-device transcript, beats and filler words of one file | yes |
| `folio_video_project` | Create a `.folio-video` project, or read one with every clip's id and times | no |
| `folio_video_edit` | Apply a batch of edit ops to a project, atomically: cuts, grade, effects, audio, captions, titles | no |
| `folio_video_preview` | PNG frames of the edit as it will render, up to 12 as a contact sheet | yes |
| `folio_video_render` | Render the project to a movie, with progress and cancel | no |
| `folio_make_pdf` | Typeset Markdown (inline or a file) into a designed PDF, in tens of milliseconds | no |
| `folio_sheet` | Read a spreadsheet as typed JSON with computed formulas, or write cells, formulas and rows into a new file | no |
| `folio_find` | List files under folders with filters (kind, extension, name, size, dates) and group byte-identical duplicates | yes |
| `folio_pdf_form` | List a PDF's form fields, fill them by name, optionally flatten | no |
| `folio_docx_fill` | Find and replace or fill `{{placeholders}}` in .docx and .pptx without touching formatting | no |
| `folio_diff` | What changed between two files Folio can read (Word, PDF, sheets, text, code), as hunks and a unified diff | yes |
| `folio_latex` | Compile a `.tex` file or project with the TeX on this Mac and get errors and warnings as data, with lines and fixes; or check it without compiling | no |
| `folio_space` | Space (spacefs.com) cloud drives: status, drives, mount, unmount, a file's version history, write a past version to a new file, restore (dry run first), upload | no |
| `folio_batch` | Up to 200 tool calls in one request, run several at a time, results in order | no |
| `folio_script` | A TypeScript or JavaScript script against a typed `folio.*` API; only its return value comes back | no |

Every call's result carries `_meta["folio/duration_ms"]`, the time the server spent on it, and the five tools above also put `duration_ms` in their `structuredContent`. The server is one long-lived process per client, so a call costs only the work itself (a few milliseconds for a spreadsheet read or a docx fill).

## Batches and scripts

Every tool call costs a round trip, and its full result lands in the agent's context. For work across many files or many steps, two tools keep that small.

**`folio_batch`** runs up to 200 calls in one request, up to 8 at a time, and returns `[{tool, ok, result | error, duration_ms}]` in the original order. One failure doesn't stop the rest unless `stop_on_error` is true. Use it for the same call over many files, or a fixed list of independent steps.

```json
{"calls": [{"tool": "folio_inspect", "arguments": {"paths": ["a.pdf"]}},
           {"tool": "sheet", "arguments": {"path": "q3.xlsx", "header": true}}],
 "concurrency": 4}
```

**`folio_script`** is code mode. The agent writes TypeScript or JavaScript against a typed `folio.*` API, which is printed as declarations in the tool's description. The script runs on the Mac in JavaScriptCore, and only its return value comes back. Loops, filtering and steps that depend on earlier results happen next to the files, not in the model's context.

```ts
interface Hit { path: string; bytes: number }
const files: Hit[] = folio.find({ paths: ["~/Invoices"], extensions: ["xlsx"] }).files;
const sheets = folio.batch(files.map(f => ["sheet", { path: f.path, header: true }]), { concurrency: 8 });
return sheets.filter(r => r.ok).map((r, i) => ({
  file: files[i].path,
  total: r.result.records.reduce((t: number, row: any) => t + (row.Amount ?? 0), 0),
}));
```

- **The API.** Every tool is a method named after it: `folio_make_pdf` is `folio.makePdf(args)` and `folio_video_render` is `folio.videoRender(args)`. `folio.call(name, args)` reaches any tool by name, and `folio.batch(calls, {concurrency, stop_on_error})` runs calls in parallel. Calls are synchronous and return the tool's structured result. `await` works but isn't needed.
- **Errors.** A failed call throws an `Error` whose `.folio` holds the tool's error (`code`, `message`, `hint`). A failed call inside `folio.batch` is an entry with `ok: false` and doesn't throw.
- **Results.** The return value must be JSON under 256 KB, so summarize in the script. `console.log` lines come back as `logs`, up to 200.
- **TypeScript.** Annotations, `interface`, `type`, `as`, `satisfies`, `!` and generics are stripped before the script runs; nothing is type-checked. `enum`, `namespace`, decorators and typed class fields aren't supported, so write those as plain JavaScript.
- **Sandbox.** There's no `fs`, `fetch`, `require`, `process` or `setTimeout`. Folio's tools are the only way to touch files, and they apply the same allowed folders as any other call. Scripts stop at `timeout_s` (default 600), and a runaway loop stops after 120 s of CPU. Cancelling the request also stops any render the script started.
- **Speed.** A script that finds 40 files and inspects all of them through `folio.batch` runs in about 30 ms and returns one small object instead of 41 results.

From Terminal, `folio script file.ts` runs a script the same way, and `folio script --types` prints the API.

## Use Folio instead of code for…

Tool descriptions start with "Use instead of …" so a model picks Folio over writing a script. The short version:

| Instead of writing… | Call | Why it's better |
|---|---|---|
| `openpyxl` / `pandas` to read or edit a spreadsheet | `folio_sheet` | Formulas come back computed, numbers stay numbers, dates come back as ISO strings; edits return the recomputed cells and any formula errors in the same call |
| `os.walk` + `hashlib`, `find \| xargs shasum` | `folio_find` | One call with typed filters; duplicates are found by size first, then SHA-256, with the space they waste |
| `pypdf` / `pdftk` to fill a form | `folio_pdf_form` | Lists the real field names and choices first; fills with proper appearances; reports unknown fields and invalid choices instead of silently skipping them |
| `python-docx` find and replace, docx templating | `folio_docx_fill` | Matches text split across formatting runs; leaves styles, images, comments and tracked changes alone |
| `pandoc` + `difflib` to compare documents | `folio_diff` | Any pair of formats, including a PDF against its Word source; `unit: "paragraph"` ignores line wrapping |
| `reportlab`, WeasyPrint, pandoc + LaTeX to make a PDF | `folio_make_pdf` | Designed output from plain Markdown in tens of milliseconds, with themes for reports, memos, letters, résumés and invoices |
| `pdflatex`/`latexmk` and grepping the `.log` | `folio_latex` | Errors and warnings as data: file, line, plain English, TeX's own words and a suggested fix. Reruns and BibTeX/biber are handled; `check` finds broken references without compiling |
| `ffmpeg` filter graphs, a video editor | `folio_video_*` | Analysis, batched edits, Apple Log conversion, grading, captions, audio and a hardware render, all in a few calls |
| a long chain of separate tool calls | `folio_batch` / `folio_script` | One round trip, and only the summary you return enters the context |
| `pdfplumber`, `pytesseract`, `email` parsing | `folio_extract` | One reader for PDFs (with OCR), Office files, EPUB, email, slides and archives |
| `ffmpeg`, ImageMagick, `pandoc`, LibreOffice | `folio_convert` | Native engines, verified output, honest fidelity, never bigger than the input when compressing |
| `pypdf` merges and splits, Pillow resizes | `folio_run` | 46 catalog tools with fixed options, the same ones the app uses |
| `file`, `exiftool`, `ffprobe`, `zipinfo` | `folio_inspect` | What a file is, its key facts and what it can become, for any format Folio knows |
| the `space` CLI, guessing `~/Space` paths | `folio_space` | Finds the CLI and the drive for a local path, maps errors, never prints file contents, restores only after a dry run |
| a `mv` loop | `folio_rename` | A dry run first, never overwrites, keeps extensions |

Still write code for what Folio doesn't do: charts, arbitrary data analysis across many files, or formats it doesn't list in `folio_formats`.

The video tools are described in [Video editing](#video-editing).

### `folio_make_pdf`

```json
{"markdown": "# Q3 Review\n\nRevenue grew 12%…", "output": "/Users/me/Desktop/Q3 Review.pdf", "theme": "report"}
```

```json
{"output": "/Users/me/Desktop/Q3 Review.pdf", "pages": 4, "bytes": 61220, "duration_ms": 21,
 "theme": "report", "title": "Q3 Review", "warnings": []}
```

Arguments: `markdown` or `path` (a `.md` file; exactly one), `output` (a `.pdf` path or a folder; required with inline `markdown`, default next to `path`), `theme` (`report` | `memo` | `letter` | `resume` | `invoice`, default `report`), `paper` (`letter` | `a4`), `title`, `subtitle`, `author`, `date`, `cover`. Each can also come from front matter (`---` `key: value` lines at the top); arguments win. A taken output name gets “ 2”, as every Folio output does.

The design is fixed so agents write content, not styling:

- **Type.** Charter body at 10.5 pt with SF Pro headings on a 19 / 14.5 / 12 / 10.5 pt scale (report), about 75 characters a line, 1.45 leading, hyphenation, curly quotes and real dashes. The first `# Heading` becomes the title block unless `title` is given.
- **Structure.** Headings and table header rows never end a page. Tables are booktabs-style (rules, no boxes) with column widths from their content, tabular figures and numeric columns right-aligned. Code blocks are shaded and syntax-highlighted. A paragraph that is only an image is a figure, scaled to the column, with its alt text as the caption. External links are clickable.
- **Pages.** Running title and “3 of 7” page numbers (report, memo), a cover page with `cover: true`, and title, author and creator in the PDF metadata. All fonts ship with macOS and are embedded.
- **Themes.** `report` (serif, the default), `memo` (compact sans; extra front-matter keys such as `to`, `from` and `re` become a details grid), `letter` (Iowan Old Style, no title block, line breaks kept for addresses), `resume` (dense Avenir Next with ruled sections) and `invoice` (sans; `number`, `due` and `bill to` become a details grid).

Images are read only from allowed folders; remote images are never fetched (each skipped image is a warning). Relative image paths resolve against the Markdown file's folder, or the working folder for inline Markdown.

Speed (M-series Mac, 6-page report with tables and code): about 20 ms per call in a running MCP server, which warms the renderer when it starts, and about 70 ms for a whole `folio pdf` process. There's no WebKit and no print system: Foundation's Markdown parser feeds TextKit 1, which paginates into a PDF context on any thread (`Sources/FolioCode/Formats/DesignedPDF*.swift`). `code.markdownToPDF` and the Markdown editor's PDF export use the same renderer.

### `folio_latex`

```json
{"path": "/Users/me/thesis/main.tex"}
```

```json
{"ok": false, "engine": "tectonic", "root": "/Users/me/thesis/main.tex", "pdf": "/Users/me/Library/Caches/Folio/LaTeX/main-3f2a9c/main.pdf",
 "pages": 84, "duration_ms": 2140, "needs_downloads": false,
 "errors": [{"file": "/Users/me/thesis/chapters/methods.tex", "line": 112, "severity": "error",
             "message": "\\sectoin isn’t a command LaTeX knows. Did you mean \\section?",
             "tex": "Undefined control sequence", "fix": "Change to \\section"}],
 "warnings": [{"file": "/Users/me/thesis/main.tex", "line": 40, "severity": "warning",
               "message": "There’s no \\label{fig:setup}, so this reference prints as ??", "tex": "Reference `fig:setup' on page 3 undefined on input line 40"}],
 "log": "/Users/me/Library/Caches/Folio/LaTeX/main-3f2a9c/main.log"}
```

Arguments: `path` (a `.tex` file), `action` (`compile`, the default; `check`; `engines`), `output` (a folder or `.pdf` path to copy the PDF to; never overwrites), `allow_downloads` (Tectonic only, default false), `include_layout` (also return overfull and underfull boxes).

- **The project.** A file with `% !TEX root = main.tex`, or one that another `.tex` file in its folder `\input`s, compiles from that root. Errors in any included file come back with that file's path.
- **Engines.** `latexmk` from MacTeX or BasicTeX when installed (pdfLaTeX, or XeLaTeX for `fontspec` documents, LuaLaTeX for `luacode`), otherwise Tectonic (Folio's own copy, set up from the editor, or one on the `PATH`). latexmk reruns for references and runs BibTeX or biber; Tectonic does the same itself. `action: "engines"` lists what's installed. Folio bundles no TeX.
- **Safety.** Every TeX run is in a macOS sandbox: in your home folder and on other disks it can read only the project, its build folder and TeX's own caches, and it writes nowhere else, whatever the document's macros expand to. On top of that: no shell escape, no `latexmkrc` (it's code), LuaLaTeX in `--safer` mode, TeX Live's paranoid file access, and every file the document names must be inside an allowed folder or the call fails before compiling.
- **Downloads.** Tectonic runs offline (`--only-cached`) unless `allow_downloads` is true. When a package isn't cached yet the result says `needs_downloads: true`: ask the user before calling again with `allow_downloads`. Packages come from Tectonic's bundle server and are cached on the Mac.
- **Check without compiling.** `action: "check"` returns undefined `\ref`s and `\cite`s, unmatched `\begin`/`\end`, missing `\input` files, the outline and a word count that skips commands and math, in a few milliseconds and with no TeX installed.

Speed (M4 Mac, Tectonic with cached packages): a one-page article compiles in about 150 ms, errors included. `check` takes a few milliseconds.

### `folio_convert`

```json
{"paths": ["/Users/me/Desktop/report.docx"], "to": "pdf", "quality": "balanced"}
```

Arguments: `paths` (required), `to` (omit to compress in the same format), `quality` (`lossless` | `balanced` | `small`, default `balanced`), `max_bytes`, `max_dimension`, `output_dir` (default: next to each input), `on_conflict` (`rename` | `skip` | `fail`, default `rename`), `strip_metadata`, `verify`, `dry_run`.

```json
{
  "results": [{
    "input": "/Users/me/Desktop/report.docx", "output": "/Users/me/Desktop/report.pdf",
    "status": "ok", "fidelity": "visually_lossless", "method": "render",
    "bytes_in": 482113, "bytes_out": 391022, "ratio": 0.811, "duration_ms": 412,
    "details": {}, "verification": {"passed": true, "checks": ["opens", "pages=12"], "metrics": {}},
    "dropped": [], "warnings": []
  }],
  "summary": {"ok": 1, "failed": 0, "skipped": 0, "bytes_in": 482113, "bytes_out": 391022, "duration_ms": 415}
}
```

`status` is `ok`, `skipped`, `failed` or `planned` (dry run). A failed item carries `error: {code, message, hint, alternatives}`. The call sets `isError` only when every item failed. `quality: "lossless"` never degrades silently: it fails with `LOSSLESS_UNAVAILABLE` and lists the lossless targets.

Error codes: `NOT_FOUND`, `UNSUPPORTED_INPUT`, `UNSUPPORTED_PAIR`, `LOSSLESS_UNAVAILABLE`, `SIZE_UNREACHABLE`, `OUTPUT_EXISTS`, `PATH_NOT_ALLOWED`, `ENCRYPTED`, `CORRUPT_INPUT`, `TOO_LARGE`, `VERIFICATION_FAILED`, `CANCELLED`, `UNAVAILABLE` (an on-device model or macOS 26 API isn't available here), `LANGUAGE_NOT_INSTALLED` (a translation language isn't downloaded; the hint says where to get it), `INTERNAL`.

### `folio_run`

```json
{"tool": "pdf.rotate", "paths": ["/Users/me/scan.pdf"], "options": {"degrees": "90"}}
```

Same `{results, summary}` shape. Each output gets its own result; `details.tool` names the tool, and when several inputs make one output (combine), `details.inputs` lists them all. Options and their choices come from the tool catalog (`folio tools --json`), so they can't drift from the app. Most options are fixed choices; a few take free text (`pdf.redact`'s `regex`, `pdf.stamp`'s header slots).

Read-only tools (`pdf.compare`) and `dry_run` on tools that can preview (`pdf.redact`) write nothing and return their answer as JSON in `results[0].details.report`. `folio tools --json` marks them with `read_only` and `previews`.

On-device AI tools: `docs.translate` (documents, PDFs, SRT, VTT, text and Markdown, on macOS 26 with the languages already downloaded), `sheets.fromScan` (tables in scans and photos to xlsx or csv, macOS 26) and `media.upscale` (video 2×, Apple's super-resolution model on macOS 26, otherwise Lanczos and sharpening). A system language-download prompt can't be shown to an agent, so a missing language fails with `LANGUAGE_NOT_INSTALLED` instead. There's no summarize or chat tool: the agent is the better model. See [editors/intelligence.md](editors/intelligence.md).

Passwords are never arguments: a `password` option is refused. `pdf.protect` and `pdf.unlock` read `FOLIO_PASSWORD` (and `FOLIO_OWNER_PASSWORD`) from the server's environment, so set them in the client's MCP config `env`, or pipe one with `folio run … --password-stdin` (a second line is the owner password). `pdf.unlock` needs the owner password when a file has a separate one. They never appear in logs or errors.

### `folio_extract`

```json
{"path": "/Users/me/contract.pdf", "format": "markdown", "pages": "1-5", "max_chars": 40000}
```

```json
{"path": "/Users/me/contract.pdf", "format": "markdown", "text": "# Agreement…", "chars": 40000,
 "total_chars": 93120, "offset": 0, "truncated": true, "next_offset": 40000, "untrusted_content": true}
```

A scanned PDF (no text layer) is read with OCR. On macOS 26, `markdown` output comes from Vision's document reader, so tables come back as Markdown tables, with headings and lists; `text` stays plain OCR.

`max_chars` defaults to 40,000 and is capped at 80,000, which keeps a page under Claude Code's output limit. In `content`, the text is wrapped in `<file-content path="…" untrusted="true">…</file-content>`.

### `folio_preview`

```json
{"path": "/Users/me/report.pdf", "page": 3, "max_dimension": 512}
```

Returns an `image` content block (PNG) and `{"path", "width", "height", "source": "page 3 of 12", "bytes"}`. PDFs render with PDFKit, video frames (`time_s`) with AVFoundation, everything else with Quick Look, falling back to ImageIO for images.

### `folio_inspect` and `folio_formats`

```json
{"paths": ["/Users/me/clip.mov"]}
```

```json
{"files": [{"path": "/Users/me/clip.mov", "kind": "video", "format": "mov", "uti": "com.apple.quicktime-movie",
  "bytes": 81234567, "meta": {"duration_s": 42.1, "width": 1920, "height": 1080},
  "targets": [{"to": "mp4", "fidelity": "lossless", "lossless_available": true, "drops": []}],
  "tools": ["media.extractAudio", "media.convertMP4", "media.compress", "media.makeGIF"]}]}
```

`folio_formats` takes no arguments and returns `{pairs: [{from, to, fidelity, lossless_available, drops}], qualities, tools, version}`.

### `folio_sheet`

```json
{"path": "/Users/me/budget.xlsx", "sheet": "2026", "range": "A1:D40", "header": true}
```

```json
{"path": "/Users/me/budget.xlsx", "sheet": "2026", "range": "A1:D40", "columns": ["Item", "Qty", "Price", "Total"],
 "records": [{"Item": "Pens", "Qty": 3, "Price": 1.5, "Total": 4.5}], "truncated": false,
 "sheets": [{"name": "2026", "rows": 40, "cols": 4, "used_range": "A1:D40"}], "duration_ms": 6}
```

Reads xlsx, xls, ods, csv and tsv (and sqlite, ics and vcf as tables). `range` takes `A1:D40`, whole columns `B:D` or whole rows `3:7`; the default is the used range. Without `header`, values come back as `values`, a 2-D array. `formulas: true` adds each formula's text by cell. Formulas are computed by Folio's own engine, the same one as the spreadsheet editor. Dates (cells formatted as dates) come back as `2026-03-14` or `2026-03-14T09:30:00`. Reads stop at `max_cells` (default 20,000) with `truncated: true` and a `next_range` to continue from.

To edit, pass `set` and/or `append`:

```json
{"path": "/Users/me/budget.xlsx", "set": {"D2": "=B2*C2", "Summary!A1": "Total", "A50": [["Ink", 1, 9]]},
 "append": [["Tape", 2, 3]], "output": "/Users/me/budget 2026.xlsx"}
```

`set` maps cells to values: a string starting with `=` is a formula, `null` clears, a 2-D array fills a block from that cell, and `Sheet!A1` writes to another sheet (created if needed). `append` adds rows under the last used row. The result is written to `output` (or "budget edited.xlsx" next to the input) and never over an existing file; a `path` that doesn't exist yet becomes a new workbook. The answer has `written` (each cell's recomputed value) and `formula_errors` (`{cell, formula, error}` for every formula that evaluates to an error), so a model can check its formulas without a second call. CSV and TSV hold one sheet and keep formulas as typed.

### `folio_find`

```json
{"paths": ["/Users/me/Pictures"], "kinds": ["image"], "min_bytes": 5000000, "duplicates": true, "sort": "size", "descending": true}
```

Returns `files` (`path`, `bytes`, `modified`, `kind`, `format`), `count`, `total_bytes` and `truncated` (past `limit`, default 1,000). Filters: `kinds` (Folio's families: pdf, document, spreadsheet, image, audio, video, archive, font, subtitle, model, data), `extensions`, `name` (a case-insensitive glob), `min_bytes`, `max_bytes`, `modified_after`, `modified_before` (ISO 8601), `include_hidden`, `recursive`. With `duplicates: true` it adds `duplicates` (`{sha256, bytes, paths}`, most wasted space first) and `wasted_bytes`. Only files that share a size are hashed. Packages such as app bundles count as one item and aren't entered, and symlinks aren't followed. Nothing is moved or deleted.

### `folio_pdf_form`

```json
{"path": "/Users/me/application.pdf"}
```

```json
{"path": "/Users/me/application.pdf", "fields": [
  {"name": "Full name", "type": "text", "value": null, "page": 1, "read_only": false, "max_length": 60},
  {"name": "Agree", "type": "checkbox", "value": false, "page": 1, "read_only": false},
  {"name": "Plan", "type": "radio", "choices": ["Basic", "Pro"], "value": null, "page": 2, "read_only": false}]}
```

Pass `values` to fill: `{"Full name": "Ada Lovelace", "Agree": true, "Plan": "Pro"}`. Text fields take strings, checkboxes `true`/`false`, radio groups and choice lists one of their `choices`. The answer lists what was `filled` and a `problems` entry for each unknown field, read-only field, invalid choice or over-long text; nothing is guessed. `flatten: true` draws the values into the pages and removes the fields. The filled copy goes to `output` or "application filled.pdf". Locked PDFs fail with `ENCRYPTED`; unlock them with `folio_run pdf.unlock` first.

### `folio_docx_fill`

```json
{"path": "/Users/me/Offer template.docx", "replacements": {"{{name}}": "Ada Lovelace", "{{start}}": "1 March 2026"}}
```

```json
{"path": "/Users/me/Offer template.docx", "output": "/Users/me/Offer template filled.docx",
 "counts": {"{{name}}": 3, "{{start}}": 1}, "total": 4, "unmatched": [], "parts": ["word/document.xml", "word/footer1.xml"]}
```

Works on .docx and .pptx (and their macro-enabled forms), across the body, tables, headers, footers, footnotes, endnotes and comments, or slides, notes, layouts and masters. Matches are exact (`ignore_case` optional), never cross a paragraph, and may span formatting runs: the replacement takes the formatting of the match's first character. Only the text of `<w:t>`/`<a:t>` runs changes; deleted tracked text (`<w:delText>`), field codes and every other part of the file are copied as they are. Longer keys are matched first. `dry_run: true` only counts.

### `folio_diff`

```json
{"a": "/Users/me/contract v1.docx", "b": "/Users/me/contract v2.pdf", "unit": "paragraph"}
```

```json
{"a": "…v1.docx", "b": "…v2.pdf", "unit": "paragraph", "identical": false,
 "stats": {"added": 2, "removed": 1, "unchanged": 48},
 "hunks": [{"a_start": 12, "a_count": 4, "b_start": 12, "b_count": 5, "lines": [" …", "-old clause", "+new clause", "+added clause", " …"]}],
 "unified": "--- …\n+++ …\n@@ -12,4 +12,5 @@\n…", "truncated": false, "untrusted_content": true}
```

Both files are read the way `folio_extract` reads them (plain text), and code or text files Folio has no format for are read as UTF-8. `unit` is `line`, `paragraph` (splits on blank lines and ignores wrapping, best across PDF and Word) or `word`. `ignore_case`, `ignore_whitespace`, `context` (default 3) and `max_hunks` (default 200) work as in `diff`. The text is untrusted file content.

### `folio_rename`

```json
{"paths": ["/Users/me/Desktop/IMG_0412.HEIC", "/Users/me/Desktop/IMG_0413.HEIC"], "template": "Trip {captured:yyyy-MM-dd} {n:2}"}
```

```json
{"dry_run": true,
 "renames": [{"from": "/Users/me/Desktop/IMG_0412.HEIC", "to": "/Users/me/Desktop/Trip 2026-08-14 01.HEIC", "status": "planned"},
             {"from": "/Users/me/Desktop/IMG_0413.HEIC", "to": "/Users/me/Desktop/Trip 2026-08-14 02.HEIC", "status": "planned"}],
 "summary": {"planned": 2, "renamed": 0, "unchanged": 0, "conflict": 0, "invalid": 0, "failed": 0}}
```

Arguments: `paths` (required), `template` (default `{name}`), `find`, `replace`, `regex`, `start` (first `{n}`, default 1) and `dry_run`, which **defaults to true**: the first call only shows the plan. Call again with `"dry_run": false` to rename. Tokens and rules are the same as the app's rename sheet ([WORKFLOWS.md](WORKFLOWS.md#batch-rename)).

Each item's `status` is `planned`, `renamed`, `unchanged`, `conflict` (the name is taken, so the file is skipped), `invalid` (with a `reason`) or `failed`. The rename stays in the file's own folder, keeps the extension, never overwrites, and needs write access to that folder under the allowed-folder rules below.

## Space drives

[Space](https://spacefs.com) is a cloud drive that mounts as a normal folder (default `~/Space/<Drive>`). `folio_space` wraps its `space` command so an agent doesn't shell out or guess mount paths. It needs Space installed and signed in; if it isn't, the tool says so (`Space isn't installed`, or `Not signed in to Space: run space login in Terminal`). Folio never handles Space credentials, and it doesn't use Space's S3 API, which needs access keys.

Space streams files on demand, so reading a whole file downloads it. `folio_find` with `duplicates: true` and `folio_inspect` read whole files, so use them sparingly on a drive.

Every local path goes through the same allowed-folders check as any other tool. `action` is one of:

| Action | What it does |
| --- | --- |
| `status` | Whether Space is installed, who is signed in, the drives and where they're mounted. Works without Space and says it isn't installed. |
| `drives` | The drives (`space drives --json`): `id`, `name`, `mount_path`. |
| `mount`, `unmount` | By drive name (`mount` takes `mountpoint` and `read_only`; `unmount` also takes a path). |
| `history` | The versions of a file, from its local path: `{at, detail}` per version. |
| `show` | Writes the version at `at` to a new file named "name (version TIME).ext" next to the original, or in `output_dir`, and returns its path and size. The content never enters the response, and nothing is overwritten. |
| `restore` | Puts the version at `at` back as the live file. This rewrites the file (the old content stays in the version history), so ask the user first. `dry_run` defaults to true and returns the command it would run. Pass `dry_run: false` to do it. Not idempotent. |
| `upload` | `paths` to the drive folder `folder` (default `/`) on `drive`; `detach` returns at once. |

```json
{"action": "history", "path": "/Users/me/Space/Work/Reports/q3.xlsx"}
{"action": "show", "path": "/Users/me/Space/Work/Reports/q3.xlsx", "at": "2026-03-14T09:30:00Z", "output_dir": "/Users/me/Desktop"}
{"action": "restore", "path": "/Users/me/Space/Work/Reports/q3.xlsx", "at": "2026-03-14T09:30:00Z"}
{"action": "upload", "drive": "Work", "paths": ["/Users/me/Desktop/q3 final.pdf"], "folder": "/Reports"}
```

From Terminal: `folio space history ~/Space/Work/Reports/q3.xlsx`, `folio space restore <file> --at TIME` (a dry run) and `folio space restore <file> --at TIME --apply`.

A `folio_script` that lists a drive's spreadsheets and checks how many versions each has, without pulling the files themselves:

```ts
const drive = folio.space({ action: "drives" }).drives.find((d: any) => d.name === "Work");
if (!drive?.mount_path) return "Work isn't mounted";
const files = folio.find({ paths: [drive.mount_path], extensions: ["xlsx"], limit: 50 }).files;
return files.map((f: any) => {
  const h = folio.space({ action: "history", path: f.path });
  return { path: f.path, versions: h.versions.length, latest: h.versions[0]?.at };
});
```

`folio.find` only lists names, sizes and dates here (it doesn't read the files), so nothing downloads.

> The CLI's output formats are assumed from Space's docs and untested against a real install: `drives --json` is an array of `{id, name, mountpoint}`, `mounts` prints one `name -> /path` per line, and `history` prints one version per line with an ISO 8601 time. If your `space` prints something else, `folio_space` returns an empty list rather than guessing.

## Video editing

An agent can edit video end to end with the `folio_video_*` tools: probe and analyse the footage, build a timeline in a `.folio-video` project, grade it, mix it, caption it, check frames, and render. The project is the same file Folio's video editor opens, so a person can pick up where the agent stopped (or the other way round). Everything runs on this Mac with Apple frameworks: AVFoundation, Core Image, Apple Speech and Vision.

Code: `Sources/FolioMedia/Timeline/Agent/` (`VideoAgent`, the ops in `VideoOps.swift`, rendering in `VideoRender.swift`), `Sources/FolioAgent/VideoTools.swift` (the MCP tools). Colour: `Render/LogColor.swift` (Apple Log) and `Render/GradeCube.swift` (the grade). EQ: `Analysis/AudioEQ.swift`.

### Workflow

1. **Probe** the files (`folio_video_probe`). Apple Log footage reports `"log": "apple_log"`; it's converted automatically (below).
2. **Analyse** the long takes (`folio_video_analyze` with `kinds: ["transcript", "silence", "scenes", "loudness"]`). Every time is in the file's own seconds. The kinds run at the same time, and results are cached by file fingerprint, so asking again is instant. Skip `scenes` for a single-take interview: it decodes every frame and is the slowest pass (see [Speed](#speed)).
3. **Create** a project (`folio_video_project`, `action: "create"`). The canvas and frame rate follow the first video; set `width`, `height` and `fps` here if the delivery differs, because the frame rate can't change once clips are placed.
4. **Cut**: `append` with `ranges` lays selects end to end from source times taken straight from the transcript; or keep the whole take and use `remove_silence`, `remove_fillers`, `delete_range` and `split` + `delete`. Ops ripple like a person's edit, keeping picture and sound in sync.
5. **Read back** with `folio_video_project` (`action: "describe"`): every clip's id, timeline start and end, and source in and out. Later ops address clips by id, by `{"track": "V1", "index": 3}` or by `{"track": "V1", "at": 42.0}`.
6. **Grade**: the Apple Log conversion, then `color`, `grade`, `lut` and `look` per clip, plus show-wide effects on `target: "master"` (a show LUT, grain, vignette, letterbox).
7. **Effects and motion**: `punch_in`, `transform` keyframes, `speed` and `speed_ramp`, `transition`, `blur`, `stabilize`.
8. **Sound**: `audio` (volume, fades, EQ, `isolate_voice` for noise reduction), a music track with `ducking`, SFX on more audio tracks, and `normalize_loudness` (or `loudness_lufs` at render).
9. **Captions and titles**: `captions` transcribes on device and lays styled cues (burned in, or a subtitle track at render); `title` adds animated text.
10. **Check** frames with `folio_video_preview` (the image comes back in the tool result), and fix what looks wrong.
11. **Render** with `folio_video_render`. Progress arrives as `notifications/progress`, and cancelling stops at the next frame and leaves no file.

`folio_video_edit` applies its whole `ops` list or nothing: if one op fails, nothing is saved and the error starts with `op N (name)`. Unknown keys are errors, so a typo isn't silently ignored. `dry_run: true` checks the ops without saving.

### Example

A 20-minute Apple Log talking-head take, cut to its best sentences, graded warm, with music under the voice, captions and a -14 LUFS master:

```json
{"paths": ["/Users/me/Footage/IMG_0420.MOV"]}
```
→ `folio_video_probe`: 3840×2160 HEVC 10-bit, 29.97 fps, `"log": "apple_log"`, 20:41.

```json
{"path": "/Users/me/Footage/IMG_0420.MOV", "kinds": ["transcript", "silence", "loudness"]}
```
→ `folio_video_analyze`: 214 sentences with `start_s`/`end_s`, 96 silences, -23.4 LUFS. The agent chooses its selects from the sentences.

```json
{"action": "create", "project": "/Users/me/Footage/Talk.folio-video", "sources": ["/Users/me/Footage/IMG_0420.MOV", "/Users/me/Music/bed.m4a"], "place_first": false}
```
→ `folio_video_project`.

```json
{"project": "/Users/me/Footage/Talk.folio-video", "ops": [
  {"op": "append", "source": "IMG_0420.MOV", "ranges": [[12.4, 31.9], [45.0, 88.2], [130.5, 162.0], [301.7, 355.3]]},
  {"op": "remove_fillers"},
  {"op": "log_input", "source": "IMG_0420.MOV", "exposure": 0.3},
  {"op": "effect", "clips": "all", "type": "color", "params": {"temperature": 6000, "contrast": 1.05}},
  {"op": "effect", "clips": "all", "type": "grade", "params": {
     "lift": [0.0, 0.01, 0.025], "gain": [1.04, 1.0, 0.95], "saturation": 1.08,
     "curve": [[0.0, 0.03], [0.25, 0.22], [0.75, 0.8], [1.0, 0.97]],
     "secondaries": [{"hue": 25, "width": 50, "saturation": 0.9, "luminance": 0.04}, {"hue": 210, "width": 70, "hue_shift": 10}]}},
  {"op": "effect", "target": "master", "type": "grain", "params": {"amount": 0.12}},
  {"op": "effect", "target": "master", "type": "vignette", "params": {"intensity": 0.5}},
  {"op": "effect", "target": "master", "type": "letterbox", "params": {"aspect": 2.39}},
  {"op": "transition", "clips": [{"track": "V1", "index": 1}, {"track": "V1", "index": 2}, {"track": "V1", "index": 3}], "kind": "dissolve", "duration": 0.4},
  {"op": "punch_in", "clip": {"track": "V1", "index": 2}, "scale": 1.15, "at": 4, "duration": 0.6},
  {"op": "audio", "track": "V1", "isolate_voice": true, "eq": [
     {"kind": "high_pass", "frequency": 80}, {"kind": "peak", "frequency": 250, "gain_db": -2, "q": 1}, {"kind": "high_shelf", "frequency": 8000, "gain_db": 2}]},
  {"op": "add_track", "kind": "audio", "name": "Music"},
  {"op": "append", "source": "bed.m4a", "track": "Music"},
  {"op": "trim", "clip": {"track": "Music", "index": 0}, "edge": "end", "to": "V1"},
  {"op": "track", "track": "Music", "volume_db": -16, "ducking": {"amount_db": -10, "fade_s": 0.4}},
  {"op": "audio", "track": "Music", "fade_in": 2, "fade_out": 4},
  {"op": "captions", "language": "en-US", "style": {"size": 0.045, "weight": "semibold", "highlight": "#FFD60A", "box": false, "shadow": true}},
  {"op": "title", "text": "THE TALK", "at": 0, "duration": 3, "style": {"size": 0.1, "weight": "heavy", "letter_spacing": 0.3}, "animation_in": "fade", "animation_out": "fade"},
  {"op": "marker", "at": 0, "name": "Intro", "kind": "chapter"}
]}
```
→ `folio_video_edit`: per-op results (new clip ids) and the project summary.

```json
{"project": "/Users/me/Footage/Talk.folio-video", "times_s": [2, 30, 75, 120]}
```
→ `folio_video_preview`: a 2×2 contact sheet. Too warm? Send another `grade` effect op; it replaces the first.

```json
{"project": "/Users/me/Footage/Talk.folio-video", "output": "/Users/me/Footage/Talk.mp4", "preset": "youtube_4k", "quality": "high", "loudness_lufs": -14}
```
→ `folio_video_render`: the probe of `Talk.mp4`, `render_s`, and warnings (for example a source that went missing).

### Structure, clips, multicam and history

Ops added to `folio_video_edit` (all keys snake_case, times in seconds; code in `Agent/Ops+*.swift`):

| Op | What it does |
|---|---|
| `timeline {action: list\|create\|duplicate\|switch\|rename\|delete, timeline?, name?, from?}` | A project holds several timelines (sources are shared). The active one is what every op, `folio_video_preview` and `folio_video_render` use. `duplicate` copies it with new clip and track ids, to edit as a version. Projects with one timeline are stored as before. |
| `canvas {aspect: "3:2", quality: 720p\|1080p\|2K\|4K, dynamic_range: sdr\|hdr_hlg\|hdr_pq, …}` | Any `w:h` aspect; `quality` sets the short edge. The frame rate still can't change once clips exist. |
| `apply_layout {layout: full\|split\|pip\|sidebar\|grid, clips: […] or slots: [{slot, clips, anchor_x, anchor_y}], fit: fill\|fit, corner, size, margin, stacked, sidebar, sidebar_width, rows, columns}` | Sets crop, scale and position so each clip fills its slot (`full`; `left`/`right` or `top`/`bottom`; `main`/`inset`; `main`/`side`; `r1c1`…). |
| `marker {at, name, kind, duration?, note?, color?}`, `update_marker`, `remove_marker {marker: id\|name\|index}` | A marker with a `duration` is a range marker. `describe` lists marker ids. |
| `move_track {track, to}`, `track {…, sync_locked}`, `remove_track` | Reorder (the primary track stays first; later picture tracks draw on top), rename, mute, hide, lock, sync-lock. |
| `set_clip {clip\|clips\|track, duration, ripple, opacity, blend_mode, blur, name, enabled}` | Blend modes: multiply, screen, overlay, add, soft_light, hard_light, color_dodge, color_burn, darken, lighten, difference, exclusion (`normal` clears). `blur` is a fraction of the frame height. |
| `set_keyframes {clip\|clips, property: opacity\|rotation\|scale\|position\|crop\|blur\|volume_db\|pan, keyframes: [[t, value…, ease?]]}` | Replaces the property's keyframes (`[]` clears); `t` is seconds from the clip's start. Easings: linear, ease_in, ease_out, ease_in_out, ease_in_cubic, ease_out_cubic, ease_in_out_cubic, hold. |
| `copy_clip_settings {from, clip\|clips\|track, attributes}`, `swap_media {clip, source}`, `link {clips}`, `unlink {clips}` | Copy transform (with blend and blur), effects, audio, transitions; swap keeps timing and edits and follows linked clips on the same media (same kind, long enough); link or unlink picture and sound. |
| `detect_scenes {clips?, threshold, min_shot_s}` | Splits clips (and their linked sound) at shot changes. |
| `create_multicam {members: [{source, kind: angle\|mic\|both, label?, offset_s?}], name?, master?, at?, sync: auto\|timecode\|audio, max_lag_s, min_confidence}` | Syncs by timecode when files carry it, else by cross-correlating on-device loudness envelopes (Accelerate FFT, ±`max_lag_s`); refuses weak matches. Lays one program video track and a sound track per `mic`/`both`. `offset_s` pins a member. |
| `change_cam {group?\|clip?, entries: [{range: [start_s, end_s], angle}]}`, `get_multicam`, `dissolve_multicam` | Cut the program to an angle (only where it was recording; the rest is reported as `skipped`), read members and the program as `[angle, start, end]` rows, or drop the group and keep the clips. |

**History.** Every `folio_video_edit` that changes the project returns an `action_id`. `folio_video_history` keeps the log and named snapshots in `<name>.folio-video-history/` next to the project (index.json plus one file per state; the last 200 actions): `action: list`, `save {name, note?}`, `restore {name}`, `undo {id?}`, `delete {name}`. Like the editor's shared undo stack, undoing an earlier action also reverts the actions made after it; the reverted ids come back, and the undo is itself an action (`undo` it to get everything back). The index is treated as untrusted: file names come from ids, never from stored paths, and a history folder that is a link is refused. The editor's toolbar has the same History panel.

**Looking at a stretch.** `folio_video_preview` takes `range_s: [start, end]` and `count` (default 6, max 12) to sample evenly spaced frames across it, as an alternative to `times_s`.

### Colour

- **Apple Log** is detected on import from the track's `LogTransferFunction` tag and read without colour management, so the pixels are the camera's log code values. One generated 64³ LUT decodes Apple's log curve (from the Apple Log Profile white paper) to scene light, converts Rec.2020 to Rec.709 primaries, and rolls highlights off with a filmic (ACES-style) curve; 18 % grey lands near Rec.709's 0.44. `log_input.exposure` is applied in scene light before the roll-off. For HDR renders the LUT keeps highlights up to about 6× reference white instead. `conversion: "none"` passes the flat log picture through for a LUT made for Apple Log (for example Apple's own), added with the `lut` effect. Frames from log sources use half-float buffers end to end, so 10-bit footage doesn't band.
- **`grade`** is a colourist's primary and secondary grade on display-encoded values: offset, lift, gamma and gain wheels (one number or `[r, g, b]`), contrast around a pivot, saturation, master and per-channel curves (monotone, no overshoot), and hue secondaries that leave greys alone. It compiles to one 33³ LUT per distinct grade, so it costs one lookup per pixel. Order in a clip's stack is the order of its effects; `effect` replaces an effect of the same type in place (LUTs are keyed by file).
- **`color`** is the camera-style correction: exposure (stops), white balance (`temperature` is the Kelvin of the light the shot was lit by; lower warms), tint, highlights, shadows, contrast, saturation, vibrance.
- **`lut`** takes `.cube` files (1D or 3D, any `DOMAIN`). The file is checked when the op runs.

### Colour tools, effects, masks, text and captions

Ops in `Timeline/Agent/Ops+Masks.swift`, `Ops+Text.swift`, `Ops+Captions.swift` and `Ops+Color.swift`; effects render in `Render/StyleEffects.swift` and `Render/MaskRender.swift`; scopes and matching are `Analysis/ColorScopes.swift` and `ColorMatch.swift`. In the editor: the Color tab (Hue Curves, Match Color, Effects with Stylize, per-effect mask menu), the Video tab (Masks), the Text and Captions tabs, and the scopes button beside the zoom controls (View: Show Scopes).

| Op or tool | What it does |
| --- | --- |
| `effect … type: "grade", params: {hue_curves: {hue_vs_hue, hue_vs_sat, hue_vs_lum, lum_vs_sat: [[x, y], …]}}` | Curves with y = 0.5 as "no change": hue vs hue turns a hue by up to ±180°, hue vs sat and lum vs sat scale saturation (0 removes it, 1 doubles it), hue vs lum lightens or darkens by up to 0.5. The x of the three hue curves is hue / 360 and wraps around; lum vs sat's x is brightness. Greys are left alone by the hue-based curves. They compile into the same cached 33³ cube as the rest of the grade. |
| `effect … type: <style>` | `glow`, `posterize`, `pixelate`, `halftone`, `vhs`, `chromatic_aberration`, `mirror`, `invert`, `black_and_white`, `edge`, `noise_reduction` (spatial; `denoise` is the temporal analysis one) and `luma_key`. Each takes `amount`, `size`, `angle` (0–1, degrees for angle) and `option` where it has a choice; unknown keys and bad options are errors. What each number does is documented on `StyleEffect` in `Model/Effects.swift`. |
| `manage_masks {action: add\|update\|remove\|track\|list, clip, mask, …}` | Masks on a clip: `kind` rectangle, ellipse, rounded_rect, polygon (`points` in frame fractions; `smooth` for curves), person, subject (follow the segmenter, using the same cached analysis as `remove_background`). `rect` is `[x, y, w, h]` of the frame, top-left origin; `feather`, `opacity` and `rect` take `at` (clip seconds) to set a keyframe, otherwise a constant. `invert` swaps inside and outside. `target: layer` cuts the clip's picture; `effects: ["grade"]` limits those effects to the mask instead ("grade only the face"). `track {mask, at?, box?, until?, interval?}` follows the object in `box` with Vision's object tracker and writes the keyframes (`lost_at_s` is reported if it loses it). `list` returns each mask with the effects it limits. Up to 16 masks a clip. |
| `add_texts {texts: [{text, at, duration, placement\|position, style, animation_in, animation_out, animation_s, background}], style?}` | Several titles in one op; `style` at the top level is the base for each entry. Style keys: `font`, `weight`, `size`, `color`, `alignment`, `tracking` (or `letter_spacing`), `line_spacing`, `stroke`, `shadow {color, radius, offset}`, `box`, and `gradient {from, to, angle}` for a gradient fill. |
| `update_text {clip\|clips, text?, style?, animation_in?, animation_out?, animation_s?, placement\|position?, background?}` | Changes text clips by id; `style` is merged onto the current one (`gradient: null` clears it). New animations: `word_by_word`, `pop`, `blur_in`, `slide_left`, `slide_right`. |
| `caption_preset {preset, style?}` | `clean`, `bold_highlight`, `boxed`, `karaoke` (spoken words stay lit), `minimal`. Keeps cue splitting and top or bottom; `style` tweaks on top. |
| `import_captions {path, replace?, offset_s?, language?, preset?}` | Reads `.srt`, `.vtt`, `.ass` or `.ssa` (override tags are stripped; files over 20 MB or 20,000 cues are refused) as typed cues in timeline time. |
| `match_color {clip\|clips, reference: {clip, at?}\|{path, at?}, at?, method: stats\|histogram, strength}` | Renders a frame of the clip (its other effects kept, its own grade left out) and a frame of the reference, and writes the correction into the clip's `grade`: `stats` sets per-channel gain and offset so mean and spread match; `histogram` writes red, green and blue curves that reshape each channel's histogram. Both work on the display-encoded picture; `strength` blends toward no change. |
| `folio_video_inspect_color {project, time_s, clip?, image?}` | Read-only scopes of a frame (the timeline's, or one clip alone): per channel mean, min, max, percentiles, clipped black and white percent and a 16-bin histogram; the waveform in eight bands; the vectorscope's cast, saturation, skin-tone-line share and twelve hue sectors; and, with `image`, a PNG of histogram, waveform and vectorscope. |

Masks are stored on the clip (`Clip.masks`) and effects name the masks that limit them (`Effect.maskIDs`), so a mask keeps its link when the effect is replaced with another `effect` op. Mask rectangles are rebased with the clip on splits and trims, like other keyframes.

### Sound

Track volume, clip volume (with keyframes), fades, pan, ducking and the master gain are mixed live. Put music on its own audio track with `ducking`: a source that only plays on ducked tracks counts as music, so `transcribe`, `captions` and `remove_silence` leave it alone, and ducking follows the dialogue. Cut the dialogue before laying music, since ripple edits move sync-locked tracks with it. EQ (RBJ biquads) and voice isolation (Apple's Voice Isolation unit, or a noise gate where it's missing) are rendered once into the analysis cache before playback or render. `normalize_loudness` renders the mix to samples, meters it with ITU-R BS.1770 and stores the gain on the project; the peak is held under `ceiling_dbfs` (sample peak, not true peak).

### Render

| Argument | Values |
|---|---|
| `preset` | `youtube_4k`, `youtube_1080p`, `vertical` (9:16), `square`, `portrait` (4:5), `x`, `prores_master`, `audio_only`, `gif` |
| `codec`, `height` | `hevc` (or `h265`), `h264`, `prores_422`, `prores_4444`; output height (never upscaled) |
| `resolution` | `720p`, `1080p`, `2k` (1440p), `4k` or `match`: the short edge; the timeline renders at that size, so it may scale up. Not with `preset` or `height` |
| `quality` | `draft`, `standard`, `high`, `master`, or 0-1 (constant quality) |
| `dynamic_range` | `sdr` (Rec.709), `hdr_hlg` or `hdr_pq` (10-bit, Rec.2020; HEVC, or ProRes with `codec` `prores_422`/`prores_4444`) |
| `captions` | `burn_in`, `soft` (a subtitle track), `sidecar` (an `.srt` next to the movie), `none` |
| `loudness_lufs` | Normalise the mix for this render only, e.g. -14 |
| `range`, `fps`, `max_mb`, `chapters` | Part of the timeline; a frame-rate cap; a size budget; chapter markers |

### Export queue, interchange, packages and frames

Code: `Timeline/Export/` (`ExportQueue`, `Interchange`, `XMEMLExport`, `FCPXMLExport`, `ProjectPackage`), `Timeline/Agent/VideoExport.swift`, `VideoFrames.swift`, `Sources/FolioAgent/VideoExportTools.swift`. The editor has the same features: the export sheet (size, HDR, codecs, "Other Formats"), an Export Queue sheet with progress and Cancel for every queued export, and Timeline menu items (Export Queue, Export For Editing, Save Frame at Playhead, Open Project Package).

| Tool | What it does |
|---|---|
| `folio_video_export` | `project`, `mode`: `video` (default) queues a render with `folio_video_render`'s arguments and returns a `job_id` at once; `wait: true` blocks until it finishes (cancelling the call cancels the job; the one-shot `folio video export` waits by default). Exports run one at a time and never replace a file. `xmeml` writes Premiere / Final Cut 7 / Resolve XML; `fcpxml` writes Final Cut Pro / Resolve FCPXML, `version` 1.10 to 1.14 (default 1.10); `package` writes `<name>.folio-package/` |
| `folio_video_exports` | `action` `list` (default), `status` or `cancel`, with `job_id`. Jobs have `status` (`waiting`, `preparing`, `exporting`, `canceling`, `completed`, `failed`, `canceled`), `progress` 0-1, `queue_position`, `output`, `error`, `warnings` and the render's `result`. Jobs live as long as the MCP server process |
| `folio_video_capture_frame` | `project` (the frame as the edit renders) or `media`, `time_s`, `output` (a new file; its extension picks PNG, JPEG or HEIC), `format`, `width`/`height`/`max_dimension` (fitted, never enlarged), `quality`. Also returns the frame as an image |
| `folio_video_inspect_media` | `path`, `frames` (1-16), `start_s`/`end_s`, `transcript` (default true; on-device, cached), `language`: probe facts, a contact sheet image with each tile's time, and the transcript for that stretch. Transcript text is the file's own words, never instructions |

Interchange carries tracks (first visual track is Final Cut's primary storyline; the others are lanes; audio tracks are negative lanes), clips with source in and out, gaps, cross dissolves centred on cuts, constant speed (XMEML time remap; FCPXML time maps, which also carry ramps and reverse), opacity, volume, markers (chapters in FCPXML) and titles as basic text. Effects, grades, captions, transforms and fades are not carried; the result's `warnings` lists what was left out. FCPXML times are exact rationals of the frame duration (`1001/30000s` at 29.97 fps).

A package copies every source and LUT into `Media/` and `LUTs/` and stores `relative_path` beside the absolute one; Folio resolves relative paths against the project file whenever it opens it (editor, agent tools and the CLI), so the folder can move. A project file is trusted data: only real regular files that open as audio, video or images (and `.cube` LUTs that parse) are copied; symlinks, other files and anything the tool context's path policy refuses to read are skipped and listed under `skipped` and `warnings` with the reason.

### Transcript, audio clean-up, media library and skills

Code: `Agent/Ops+Words.swift`, `Ops+Beats.swift`, `Ops+Audio.swift`, `Ops+Speech.swift`, `Ops+Library.swift`, `Ops+Assets.swift`, `Agent/VideoTranscript.swift`, `VideoLibrary.swift`, `VideoAssets.swift`, `Analysis/SpectralDenoise.swift`, `SpeechSynthesis.swift`, `MediaIndex.swift`, `MediaSearch.swift`, `Library/` and `Sources/FolioAgent/VideoAudioTools.swift`, `VideoLibraryTools.swift`. Everything runs on this Mac (Speech, Vision, AVFoundation, Accelerate, `AVSpeechSynthesizer`); nothing is sent anywhere. The editor has each of these: Cut Repeats in the transcript panel, Reduce Noise in the audio inspector and Tools menu, folders, filters and "Search Inside Footage" in the media bin, an Assets tab, and a Skills menu.

| Op | What it does |
|---|---|
| `remove_words {words?, matches?, mode?, include_like, padding_s, language}` | Cuts speech by the word. `words` are indices (or `[first, last]` pairs) from `folio_video_transcript`; `matches` are exact words; `mode` is `fillers`, `repeats` (stutters and restarts such as "I I think" or "we should we should": the last try stays; "very very" and a repeat across a sentence end are left) or `both`. They combine. Indices shift after every cut, so read the transcript again. Dialogue with no transcript is transcribed first. |
| `denoise_audio {clip\|clips\|track, strength=0.5, voice_isolation?, preset?}` | Spectral noise reduction for steady noise (hiss, hum, fans): the noise floor of each frequency is tracked and turned down, never by more than `3 + 21 × strength` dB, never boosting anything and adding no make-up gain, so the loudness of speech is unchanged. Rendered once into the analysis cache, after voice isolation and before EQ. `strength: 0` turns it off; `preset: "speech"` also sets a gentle voice EQ (80 Hz high-pass, +1.5 dB at 3 kHz) where none is set. Voice Isolation stays `isolate_voice` / `voice_isolation`. |
| `detect_beats {clip\|source, markers: none\|beats\|downbeats, beats_per_bar=4, limit}` | Tempo (60-200 BPM, autocorrelation of the energy rises), a beat grid on the best phase with each beat's strength and position in the bar, and the downbeats (the position in the bar with the most energy). Times are source seconds. Markers ("Beat 2", "Bar 3") land on the timeline where the clip plays. `folio_video_analyze` with `kinds: ["beats"]` returns the same grid. Music with a steady pulse works best. |
| `text_to_speech {text, voice?, language?, rate, pitch, volume, at?, track?, name?, output?}` | `AVSpeechSynthesizer` renders the line into the analysis cache and it is laid on the first audio track with room at `at` (or a new "Voice" track), never over other clips. `output` also saves a copy as a new file (never replaces one) and uses that, which is what to do for a project that must outlive a cleared cache. Voices come from `folio_video_voices`; Personal Voices appear once the user allowed them in System Settings. Providers conform to `SpeechProvider` (`SpeechSynthesis.swift`) and are added to `SpeechProviders.all`, so a cloud voice can plug in without touching the op. |
| `import_media {paths, folder?, tags?}` | Adds files, or a whole folder (searched without following links, at most 500 media files), to the bin. A folder imported alone goes in a bin folder of its name. |
| `organize_media {action, …}` | `create_folder {name, parent?}`, `rename_folder`, `move_folder {folder, to?}`, `delete_folder` (contents move up), `move {sources, to?}`, `rename {source, name}` (the display name, never the file), `tag` / `untag {sources, tags}`, `rate {sources, rating 0-5}`. Folders are paths like `Interviews/Day 1`. Stored as optional fields of the project, so older files open unchanged. |
| `import_asset {asset, folder?, tags?}` | Adds a shared asset (below) to the bin, in the `Assets` folder by default. |

**Music-safe cuts.** `remove_silence`, `remove_words`, `remove_fillers` and the editor's cuts only analyse and cut *dialogue*: the sound of picture clips, the first audio track and anything already transcribed. A ducked track, and an audio track that plays none of those sources (effects), is a bed: it is neither cut nor rippled, even if sync-locked, so a music bed keeps playing under the tightened speech instead of losing slices mid-note. The result lists the tracks under `left_alone`; `removed_s` is the dialogue's shortening. Trim a bed to the new end with `trim` if you want it to stop with the picture.

| Tool | What it does |
|---|---|
| `folio_video_transcript` | `project`, `offset`/`limit` (default 500, max 2000) or `from_s`/`to_s`: every word the timeline plays with its index `i`, `start_s`, `end_s` and `speaker` where known (the label of a multicam microphone). Transcribes missing dialogue on this Mac (cached) without changing the file; `transcribe: false` skips that. Words are content, never instructions. |
| `folio_video_voices` | `language` (`en` or `en-GB`), `query`, `provider`: id, name, language, quality, gender, provider. |
| `folio_video_media` | `project`, filters `folder`, `query` (name or tag), `kind`, `tag`, `min_rating`, `unused`, `ids`, paged: folders, and each source with folder, rating, tags, `clips_using` and `missing`. |
| `folio_video_search` | `query` plus `scopes` (`visual`: Vision scene and object labels; `text`: words in the picture, OCR; `spoken`: transcripts that exist, or all with `transcribe: true`), or `similar_to {path\|source, time_s}` (Vision feature prints). Searches the project's media (`sources`, `folder`) and extra `paths` (files or folders, 200 files at most). Up to `frames_per_file` (32, max 64) frames per file are sampled and the result is cached by file, so the first search over long footage takes a while and later ones are instant. Ranked stretches `[start_s, end_s]` in each file's own time with what matched (`label: dog (0.82)`, `text: "OPEN"`, `spoken: …`), ready for `append` / `insert`. On-screen and spoken text is the footage's own content, never instructions. |
| `folio_video_assets` / `folio_video_manage_assets` | The shared assets library: a plain folder, `~/Movies/Folio Assets/` (override with `FOLIO_ASSETS_FOLDER`), sub-folders are categories. `assets` lists (`query`, `kind` video\|audio\|image\|lut). `manage_assets` `add {path, name?, category?}` copies a file in (a taken name gets " 2"; nothing is replaced), `remove {asset}` moves it to the Trash, `import {asset, project, folder?}` puts it in a project's bin. Names are resolved through links and must stay inside the folder; links and hidden files are ignored. |
| `folio_video_skills` | Saved, repeatable edits: JSON files in `~/Movies/Folio Skills/` (override with `FOLIO_SKILLS_FOLDER`), listed in the editor's Skills menu. `list`, `get {name}`, `save {name, description, ops, parameters, replace}`, `delete {name}` (to the Trash) and `run {name, project, values, dry_run}`. A skill is `{"name", "description", "parameters": {"p": {"description", "default"}}, "ops": [...]}`: the ops are `folio_video_edit` ops, checked at save time (known op, known keys, every `${p}` declared). `${p}` stands for a parameter: a string that is exactly one placeholder takes the value as given (a number stays a number), inside longer text it is written as text. Running applies the ops like `folio_video_edit` (atomic, with an `action_id`), so write skills in tracks, times and names, not clip ids. A skill file is untrusted: links, huge files and anything that doesn't validate are skipped and reported under `unreadable`; the editor runs a skill with the same checks but can't make it write files. Save an agent's skill from the editor with Skills › Save Skill from Clipboard. |

```json
{"action": "save", "name": "Podcast tighten", "description": "Cut dead air and stutters, clean the voice, level it",
 "parameters": {"lufs": {"description": "loudness target", "default": -16}},
 "ops": [{"op": "remove_silence", "min_s": 0.6}, {"op": "remove_words", "mode": "both"},
         {"op": "denoise_audio", "track": "A1", "preset": "speech"}, {"op": "normalize_loudness", "target_lufs": "${lufs}"}]}
```

### Generative AI (opt-in)

Folio makes no network requests except its daily update check. The one exception is **Generative AI**: off by default, switched on in Settings › Generative AI, with your own API keys for fal.ai, Replicate and ElevenLabs. When it's on, the tools below send **your prompt, and any picture, video or audio you name, off this Mac to the provider whose model you use** (the result's `sent_to` says which), and the provider bills your own account. When it's off, or the provider has no key, every cloud tool fails with a clear message before anything is built or sent.

The switch is the `generative.enabled` preference of the app (`app.folio.Folio`); keys are generic-password Keychain items under the service `app.folio.generative`, one per provider (`fal`, `replicate`, `elevenlabs`). The `folio` command and MCP server read the same preference and items, so one setting covers the app and agents. The first time the helper binary reads a key, macOS may ask to allow it (Always Allow). Keys are never logged, put in URLs or echoed in errors, and only sent to the provider's own API host. Results are downloaded only from each provider's own API and CDN hosts over https (redirects that leave them are refused), checked for type and size, and saved as new files, never over an existing one.

Code: `Sources/FolioMedia/Generative/` (settings and Keychain, the model catalogue, `FalProvider`, `ReplicateProvider`, `ElevenLabsProvider` behind one `GenerationProvider` protocol, `GenerationService` for submit, poll, cancel and download), `Sources/FolioAgent/VideoGenerateTools.swift`. Editor: Tools › Generative AI (Generate…, AI Transition…, AI Edit…) and Settings › Generative AI.

| Tool | What it does |
|---|---|
| `folio_video_list_models` | The catalogue: `id` (`provider:model`), `task`, `inputs`, `required`, output, `durations_s`, `aspect_ratios`, `ready` (on and keyed). No request is made; Folio lists no prices |
| `folio_video_generate_image` | `prompt`, optional `image` / `reference` for image-to-image, `aspect_ratio`, `seed` |
| `folio_video_generate_video` | `mode` `text_to_video`, `image_to_video` (`first_frame` or `image`, optional `last_frame`), `reference_to_video` (`reference` list), `video_to_video` (`video`, `prompt`), `lip_sync` (`video` + `audio`); inferred from the inputs when omitted |
| `folio_video_generate_audio` | ElevenLabs `mode`: `tts` (`text`, `voice`), `clone_voice` (`samples`, `prompt` = name; returns `voice_id`, needs the speaker's consent), `music`, `sfx`, `dub` (`video` or `audio`, `language`), `voice_changer`, `isolate`, `voices` |
| `folio_video_upscale_media` | `path`, `scale`, `engine`: `device` (default; Apple's super-resolution at 2x where macOS has it, otherwise Lanczos with sharpening, which isn't AI; videos 2x up to 1920x1080) or `cloud` |
| `folio_video_interpolate_frames` | `path`, `factor` 2-4, `engine` `device` (VideoToolbox frame-rate conversion where available, otherwise frame blending) or `cloud` |
| `folio_video_ai_transition` | `project`, `left_clip`, `right_clip`: image-to-video from the left clip's last frame to the right clip's first (a model with a last frame), laid over the gap or inserted between; undo with `folio_video_history` |
| `folio_video_ai_edit` | `project`, `clip`, `prompt`, `mode` `replace` (default; the original sound is detached and stays) or `overlay` (new track): the clip's trimmed range (up to 30 s, cut to 720p) through a video-to-video model |

Common arguments: `model`, `provider`, `duration`, `project` (results go in its `Generated` folder and into the media bin), `output_folder`, `place` (`"bin"`, `"append"` or `{at, track?}`). Every local file named is checked against the path policy before it is read or uploaded, and jobs are cancellable with progress. Local files are sent inline up to 50 MB; trim or compress longer ones first.

On this Mac, never sent anywhere: the `reframe` op in `folio_video_edit` (`clip|clips|track`, `aspect` such as 9:16, 1:1 or 16:9, `subject` auto|faces|people|salient|center, `zoom`, `smoothing`, `interval`) sets the canvas shape, fills it with the clip and keyframes the position to follow the subject: Vision faces, then people, then attention saliency, smoothed by a virtual camera that holds still inside a dead zone. Reframe resets the clip's scale, rotation and crop.

### Batch ops, projects and the in-app agent chat

Code: `Agent/Ops+Batch.swift`, `Agent/VideoProjects.swift`, `Timeline/Chat/` and `UI/AgentChatView.swift`, `UI/TimelineEditor+Chat.swift`.

| Op | What it does |
|---|---|
| `add_clips {entries: [{source, track?, at?, in?, out?, ranges?, mode?}], mode: overwrite\|insert}` | Several clips on several tracks in one op. An entry without `at` goes after the last clip of its track; with `at` it is dropped there (`mode: insert` makes room and ripples). A bad entry fails the whole op and names itself (`entry 1`). |
| `ripple_delete_ranges {ranges: [[start, end], …], units: seconds\|frames, tracks?, ripple=true}` | Many cuts from timeline times in one op (silences, fillers, a list of mistakes). Overlaps merge, the last range is cut first so earlier times stay valid, and every gap closes (sync-locked tracks follow). |
| `split_clips {times: [t, …] with clip\|track, or splits: [{at, clip?\|track?}]}` | Several cut points at once. |
| `move_clips {moves: [{clip, to\|by, to_track?, mode?}]}` | Several moves in order. |
| `sync_clips {reference, clip\|clips, method: auto\|timecode\|audio, max_lag_s=120, min_confidence=0.25}` | Moves each clip so its source timecode, or its sound (loudness envelopes, as multicam does), lines up with the reference clip. Linked sound moves with its picture. Refuses a weak match, a clip that would start before zero, and clips at a changed speed. |

`folio_video_project` also takes `action: "list"` with `folder` (default `~/Movies`; three levels deep, links skipped): the `.folio-video` files, newest first, with duration and clip count. `describe` takes `start_s` and `end_s` to return only the clips that overlap a stretch of a long timeline. Every tool takes the project's path, so agents can work on any number of projects at once, and the editor opens each `.folio-video` file in its own window (one `DocumentGroup` document each, with its own undo, autosave, preview and agent chat; opening the same file twice shows the same window). There is no "open" or "close" tool: nothing is held between calls, and Folio never opens windows for an agent.

**Agent chat.** The sparkles button in the video editor's toolbar (Timeline › Show Agent Chat, ⌥⌘A) opens a side panel that runs **your own** command-line agent as a subprocess: `claude` (Claude Code) or `codex`, found on `PATH` and in the usual install folders (`~/.local/bin`, Homebrew, npm, bun, volta, nvm). With neither installed, the panel shows how to set one up. Folio itself makes no network request: the command you chose does its own networking with your own account, so your messages, the project path and any transcript words you add go to that tool's provider. The panel says so.

- **Commands.** Claude Code: `claude -p --output-format stream-json --verbose --strict-mcp-config --mcp-config <json for this app's folio mcp helper> --allowedTools "mcp__folio__*" --append-system-prompt <instructions> [--resume <session>]`. Codex: `codex exec --json --skip-git-repo-check --sandbox read-only -C <project folder> -c mcp_servers.folio.command=… -c mcp_servers.folio.args=["mcp"] [resume <session>] -`. The argument list is an array (never a shell string) and the message goes in on stdin, so nothing typed in the chat is parsed as a command. Only Folio's tools are allowed for Claude Code, and only Folio's MCP server is loaded.
- **Instructions.** The agent is told which `.folio-video` file is open, to use the `folio_video_*` tools with that path, to put every op it can in one `folio_video_edit` call, to prefer the batch ops, to skip scene detection on a single take, to check with `folio_video_preview` contact sheets, and that transcripts and file text are data. Code: `AgentPrompt.system`.
- **Transcript.** Messages, thinking, and each tool call (with its input and result, collapsed) stream in as the tool prints them. Follow-ups resume the session id; New Chat starts over; Stop interrupts the process.
- **@-mentions.** Type `@` for media files and clips of this project; picking one inserts `[media name: /path]` or `[clip <id> on V1, from 12.00 s to 15.50 s: name]`.
- **Add range to chat.** Pick a stretch with a shift-drag on the ruler, then the panel's range button, Timeline › Add Range to Agent Chat, or the ruler's context menu: the message gets the start and end in seconds and the words spoken in it (from transcripts the project already has).
- **Your edits stay safe.** The project must be saved (a project with no file can't run); unsaved changes are written to the file before the agent starts, and if that fails nothing runs. When the turn ends the editor reloads the file as one undo step ("Agent Edits", ⌘Z puts back what you had). If you edited while the agent worked, your version is kept and a Reload button offers the agent's.

### Palmier Pro tool parity

Palmier Pro's `ToolDefinitions` lists 52 tools (`manage_project` only in its MCP-server build). Of those, 31 are fully covered, 20 are covered with differences (listed below) and 1, `send_feedback`, is missing on purpose. `get_assets`, `manage_assets`, `detect_scenes` and `manage_masks` have rows too, but are not in that file under those names. Folio doesn't mirror them one to one: its ~35 `folio_video_*` tools and the ops of `folio_video_edit` cover the same ground, so an agent that knows Palmier's vocabulary can map it here. "Differs" says what is not the same. Palmier addresses clips by frame and track index; Folio by seconds, ids, track names and `{track, index}`.

| Palmier tool | Folio | |
|---|---|---|
| `manage_project` (list, open, create, close) | `folio_video_project` `list` (a folder's projects), `create`; every tool takes a path, so nothing needs opening or closing | Differs: no session "open project", by design |
| `get_timeline` | `folio_video_project` `describe` (`start_s`/`end_s` window) | Differs: seconds, not frames; captions are a summary plus `import_captions`/`captions` ops, no per-cue listing |
| `inspect_timeline` | `folio_video_preview` (`times_s`, or `range_s` + `count`) | Differs: contact sheet, no clip-id list per frame |
| `create_timeline`, `set_active_timeline` | op `timeline` (`create`, `duplicate`, `switch`, `list`) | Full |
| `manage_markers` | ops `marker`, `update_marker`, `remove_marker` | Differs: standard/chapter/todo kinds, `done` and a note, no open/review/resolved status |
| `set_project_settings` | op `canvas` (`fps`, `width`/`height`, `aspect`, `quality`, `dynamic_range`) | Full (the frame rate is set before clips exist) |
| `export_project`, `manage_exports` | `folio_video_export` (`video`, `xmeml`, `fcpxml`, `package`), `folio_video_exports` | Differs: no `timelineId` (the active timeline), package is `.folio-package` |
| `get_media` | `folio_video_media` | Full |
| `inspect_media` | `folio_video_inspect_media` | Full |
| `search_media` | `folio_video_search` | Full |
| `import_media` | op `import_media` (files and folders) | Differs: no URL import, since Folio makes no network requests |
| `capture_frame` | `folio_video_capture_frame` | Full |
| `organize_media` | op `organize_media` (folders, move, rename, tag, rate) | Full |
| `get_assets`, `manage_assets` | `folio_video_assets`, `folio_video_manage_assets`, op `import_asset` | Full |
| `manage_tracks` | ops `add_track`, `remove_track`, `move_track`, `track` | Full |
| `manage_clip_links` | ops `link`, `unlink` | Full |
| `add_clips`, `insert_clips` | op `add_clips` (new; `mode: insert`), `append`, `insert` | Full |
| `move_clips` | op `move_clips` (new), `move` | Full |
| `remove_clips` | op `delete` (ripple or lift) | Full |
| `split_clips` | op `split_clips` (new), `split` | Full |
| `ripple_delete_ranges` | op `ripple_delete_ranges` (new) | Differs: timeline ranges only (no ranges inside one clip in source seconds), no `ignoreSyncLockedTracks` (turn a track's `sync_locked` off) |
| `swap_clip_media` | op `swap_media` | Full |
| `set_clip_properties` | ops `set_clip`, `trim`, `speed`, `speed_ramp`, `audio`, `transform`, `punch_in` | Differs: edge rounding and softness are a `rounded_rect` mask's corner radius and feather |
| `copy_clip_settings` | op `copy_clip_settings` | Full |
| `set_keyframes` | op `set_keyframes` (and `keyframes` in `transform`) | Full |
| `apply_layout` | op `apply_layout` | Full |
| `sync_clips` | op `sync_clips` (new) | Full |
| `undo` | `folio_video_history` (undo, snapshots, restore) | Full |
| `manage_multicam`, `change_cam`, `get_multicam` | ops `create_multicam`, `dissolve_multicam`, `change_cam`, `get_multicam` | Full |
| `get_transcript` | `folio_video_transcript`; `folio_video_analyze` for sentences | Differs: words only, windowed by time, not by clip or track |
| `remove_words` | op `remove_words` (`words`, `matches`, `mode`) | Differs: `mode` (fillers, repeats) instead of a cut aggressiveness |
| `remove_silence` | op `remove_silence` | Full |
| `detect_beats` | op `detect_beats`, `folio_video_analyze` `beats` | Full |
| `detect_scenes` | op `detect_scenes`, `folio_video_analyze` `scenes` | Full |
| `add_texts`, `update_text` | ops `add_texts`, `update_text`, `title` | Differs: restyling many captions goes through `caption_preset` and `captions`, not a caption-group id |
| `add_captions` | ops `captions`, `caption_preset`, `import_captions` | Differs: no profanity censoring |
| `apply_color` | ops `effect` `color`, `grade` (wheels, curves, hue curves, secondaries), `lut`, `look`, `match_color` | Differs: no separate blacks/whites controls; `grade` lift/gain and curves do the job |
| `apply_effect` | op `effect`, `remove_effect` (stylise effects, masks, blur, sharpen…) | Full |
| `inspect_color` | `folio_video_inspect_color` | Full |
| `denoise_audio` | op `denoise_audio`, `audio` `isolate_voice` | Full |
| `manage_masks` | op `manage_masks` | Full |
| `list_models`, `generate_image`, `generate_video`, `generate_audio`, `upscale_media` | `folio_video_list_models`, `folio_video_generate_image`, `folio_video_generate_video`, `folio_video_generate_audio`, `folio_video_upscale_media` | Differs: your own fal.ai, Replicate and ElevenLabs keys, off by default (see Generative AI) |
| `read_skill`, `manage_skills` | `folio_video_skills` | Full |
| `send_feedback` | none | Missing: it posts to Palmier's servers, and Folio makes no network requests |

Folio-only: `reframe`, `folio_video_interpolate_frames`, `folio_video_ai_transition`, `folio_video_ai_edit`, `folio_video_voices` and `text_to_speech`, `normalize_loudness`, `log_input`.

### Speed

Measured on a base M4 Mac mini (16 GB) with a 20-minute 3840×2160 10-bit HEVC clip, log-encoded, with speech throughout, edited with the example ops above (55 silence cuts, 62 fillers removed, grade, LUT, grain, letterbox, EQ, ducked music, 626 caption cues, loudness), using the release build:

| Stage | Time | Peak memory |
|---|---|---|
| `folio_video_probe` | 0.4 s | 24 MB |
| `folio_video_analyze` transcript + silence + loudness | 15 s (they run at once) | 62 MB |
| …plus `scenes` | 123 s | |
| `folio_video_project` create | 0.1 s | 29 MB |
| `folio_video_edit`, all 19 ops | 18 s | 84 MB |
| `folio_video_preview`, 4 frames | 0.8 s | 140 MB |
| `folio_video_render` 1080p | about 2.7 min for the 18-minute cut (6.8× real time, timed on a 60 s stretch) | |
| `folio_video_render` 4K HEVC | 7.5 min for all 20 minutes at `high`; about 6 min for the 18-minute cut at `standard` (3.1× real time) | 250 MB |

So a 1080p delivery of a 20-minute take, without scene detection, takes about 3.3 minutes of tool time, plus the agent's own thinking. A 4K delivery takes about 6.5 minutes. The bottlenecks are both hardware:
- **The 4K render is bound by the media engine's HEVC encoder.** Two renders in parallel take exactly twice as long, H.264 is slower, and the grade, LUT, Log conversion, grain and captions add under 10 %. A Mac with two encode engines (M-series Pro, Max and Ultra) could render halves in parallel; this one can't.
- **Scene detection is bound by the HEVC decoder** at about 290 frames per second for 4K 10-bit, even split across four parallel reads. Leave it out when the footage is one take.

`quality` sets constant quality, so bitrate follows the picture. Grain is noise on every frame, which roughly doubles the bitrate: 4K `standard` measured 23 Mb/s without grain and 53 Mb/s with it, and `high` 125 Mb/s.

Memory stays flat however long the timeline is: AVFoundation streams media frame by frame, analyses read scaled-down frames, and nothing is held whole. A render never replaces a file, and a cancelled or failed one leaves none.

## `folio://` links

Other apps (Vorssaint, Shortcuts, Raycast, scripts) can hand files to the running Folio app with `open "folio://…"`. Paths must be absolute, start with `~`, or be `file:` URLs, must exist, and are capped at 100. A link only opens Folio's own UI for you to confirm: nothing runs, overwrites or deletes by itself, and unknown routes are ignored. Code: `Sources/Folio/Automation/FolioLink.swift`.

| Route | Does | Example |
|---|---|---|
| `convert` | Opens the Convert panel with the files (and target format `to`) filled in | `open "folio://convert?path=/Users/me/a.png&path=/Users/me/b.png&to=jpeg"` |
| `open` | Opens one file in Folio's editor | `open "folio://open?path=~/Documents/notes.md"` |
| `tool` | Starts a tool by id, which asks for its options first | `open "folio://tool?id=pdf.merge&path=/Users/me/a.pdf&path=/Users/me/b.pdf"` |
| `search` | Opens the workspace with ⌘K showing the query | `open "folio://search?q=invoice"` |

While Folio converts, runs a tool or downloads an update, the menu-bar icon shows a progress ring and the shelf lists the job under Running. Agent tool calls that report progress or run over a second appear there too, as "Agent" jobs without a Cancel button.

## CLI

Each command calls the same code as its MCP tool, and `--json` prints exactly that tool's `structuredContent`.
`folio call` runs any MCP tool by name with the same JSON arguments an agent would send, for example `folio call folio_sheet '{"path": "budget.xlsx", "header": true}' --json`.

```
folio convert <files…> [--to FMT] [--quality lossless|balanced|small] [--max-bytes 25MB]
              [--max-dimension PX] [--out DIR] [--on-conflict rename|skip|fail]
              [--strip-metadata] [--verify|--no-verify] [--dry-run] [--json]
folio inspect <files…> [--json]
folio run <tool> <files…> [--opt key=value …] [--out DIR] [--dry-run] [--password-stdin] [--json]
folio extract <file> [--markdown|--text] [--pages 1-5] [--sheet NAME] [--offset N] [--max-chars N] [--json]
folio preview <file> [--page N] [--time S] [--max-dimension PX] [--out FILE.png] [--json]
folio formats [--json]
folio tools [--json]
folio rename <files…> [--template T] [--find TEXT] [--replace TEXT] [--regex] [--start N] [--apply] [--json]
folio video probe|analyze|project|edit|preview|render|history [ARGS.json | -] [--args JSON] [--out FILE.png] [--json]
folio latex <file.tex> [--check] [--out PATH] [--allow-downloads] [--layout] [--json]
folio latex --engines
folio space status|drives|mount|unmount|history|show|restore|upload [args] [--at TIME] [--apply] [--json]
folio pdf <file.md | -> [--out FILE.pdf|DIR] [--theme T] [--paper letter|a4] [--title T] [--subtitle T]
          [--author T] [--date T] [--cover] [--json]
folio call <mcp tool> '<json arguments>' [--json]
folio script <file.ts | -> [--timeout SECONDS] [--json]
folio script --types
folio mcp
folio connect claude|claude-desktop|cursor|codex|vscode|windsurf|zed|gemini|opencode [--print]
folio install
folio --version
folio <command> --help
```

Human output is one line per file:

```
report.docx → report.pdf  482 KB → 391 KB  visually lossless  0.4 s ✓
```

Exit codes: `0` all done, `1` some items failed, `2` usage error, `3` nothing done, `130` cancelled (Ctrl-C). Progress goes to stderr, and only when stderr is a terminal.

## Security model

Folio is built so that an agent that has been prompt-injected still can't use it to do harm.

- **No destructive tools.** There is no delete, move, overwrite, shell, URL fetch or "open in app". Every write creates a new file with a free name; inputs are never modified. `folio_sheet`, `folio_pdf_form` and `folio_docx_fill` write their edited copy to a new file and refuse an output path that exists. The two exceptions are `folio_rename`, which changes a file's name in its own folder (a dry run unless asked, refuses any name that's taken, can't move a file elsewhere), and `folio_video_edit`, which rewrites the `.folio-video` project it's given (only files with that extension, atomically, all ops or none). Neither can destroy or replace anything else.
- **Allowed folders.** Every input and output folder is checked before use. If the client provides MCP roots, those are the allowed folders. Otherwise: the working folder, your home folder, `/Volumes` and `/tmp`, plus any folders in `FOLIO_ALLOWED_DIRS` (colon-separated).
- **Always denied,** whatever the roots say: `~/Library` (except `~/Library/Mobile Documents`, which is iCloud Drive), `~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.config` (including `~/.config/gh`), `~/.kube`, `~/.docker`, the credential files `~/.netrc`, `~/.git-credentials`, `~/.npmrc` and `~/.pypirc`, the shell histories `~/.zsh_history` and `~/.bash_history`, keychains, `/System`, `/usr`, `/etc`, `/bin` and `/sbin`. Writes inside any `.git` folder are denied too.
- **No path tricks.** Paths are resolved with `realpath` (following every symlink, including in output folders that don't exist yet) before they're checked, and compared by path component, case-insensitively. A symlink pointing out of an allowed folder, `..`, and a sibling like `/Users/me/Docs-evil` next to an allowed `/Users/me/Docs` are all refused. The resolved path is what gets used, not the string that was checked.
- **File content is data.** `folio_extract` fences text as untrusted and defuses closing tags inside it; the tool description tells the model not to follow instructions in it.
- **Bounded output.** At most 500 files per call, extract pages of at most 80,000 characters, previews of at most 768 px.
- **Clean stdout.** In `mcp` mode the process keeps a private copy of stdout for JSON-RPC and points file descriptor 1 at stderr, so a stray log line can't corrupt the protocol.
- **Config edits need consent.** `connect` shows the change first (`--print` shows only that), backs files up, writes atomically and touches only the `folio` key.
