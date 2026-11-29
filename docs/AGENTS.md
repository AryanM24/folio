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
| `folio_sheet` | Read a spreadsheet as typed JSON with computed formulas, or write cells, formulas and rows into a new file | no |
| `folio_find` | List files under folders with filters (kind, extension, name, size, dates) and group byte-identical duplicates | yes |
| `folio_pdf_form` | List a PDF's form fields, fill them by name, optionally flatten | no |
| `folio_docx_fill` | Find and replace or fill `{{placeholders}}` in .docx and .pptx without touching formatting | no |
| `folio_diff` | What changed between two files Folio can read (Word, PDF, sheets, text, code), as hunks and a unified diff | yes |

Every call's result carries `_meta["folio/duration_ms"]`, the time the server spent on it, and the five tools above also put `duration_ms` in their `structuredContent`. The server is one long-lived process per client, so a call costs only the work itself (a few milliseconds for a spreadsheet read or a docx fill).

## Use Folio instead of code for…

Tool descriptions start with "Use instead of …" so a model picks Folio over writing a script. The short version:

| Instead of writing… | Call | Why it's better |
|---|---|---|
| `openpyxl` / `pandas` to read or edit a spreadsheet | `folio_sheet` | Formulas come back computed, numbers stay numbers, dates come back as ISO strings; edits return the recomputed cells and any formula errors in the same call |
| `os.walk` + `hashlib`, `find \| xargs shasum` | `folio_find` | One call with typed filters; duplicates are found by size first, then SHA-256, with the space they waste |
| `pypdf` / `pdftk` to fill a form | `folio_pdf_form` | Lists the real field names and choices first; fills with proper appearances; reports unknown fields and invalid choices instead of silently skipping them |
| `python-docx` find and replace, docx templating | `folio_docx_fill` | Matches text split across formatting runs; leaves styles, images, comments and tracked changes alone |
| `pandoc` + `difflib` to compare documents | `folio_diff` | Any pair of formats, including a PDF against its Word source; `unit: "paragraph"` ignores line wrapping |
| `pdfplumber`, `pytesseract`, `email` parsing | `folio_extract` | One reader for PDFs (with OCR), Office files, EPUB, email, slides and archives |
| `ffmpeg`, ImageMagick, `pandoc`, LibreOffice | `folio_convert` | Native engines, verified output, honest fidelity, never bigger than the input when compressing |
| `pypdf` merges and splits, Pillow resizes | `folio_run` | 46 catalog tools with fixed options, the same ones the app uses |
| `file`, `exiftool`, `ffprobe`, `zipinfo` | `folio_inspect` | What a file is, its key facts and what it can become, for any format Folio knows |
| a `mv` loop | `folio_rename` | A dry run first, never overwrites, keeps extensions |

Still write code for what Folio doesn't do: charts, arbitrary data analysis across many files, or formats it doesn't list in `folio_formats`.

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
folio call <mcp tool> '<json arguments>' [--json]
folio mcp
folio connect claude|claude-desktop|cursor|codex [--print]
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

- **No destructive tools.** There is no delete, move, overwrite, shell, URL fetch or "open in app". Every write creates a new file with a free name; inputs are never modified. `folio_sheet`, `folio_pdf_form` and `folio_docx_fill` write their edited copy to a new file and refuse an output path that exists. The one exception is `folio_rename`, which changes a file's name in its own folder: it's a dry run unless asked, refuses any name that's taken, and can't move a file elsewhere, so it can't destroy or replace anything.
- **Allowed folders.** Every input and output folder is checked before use. If the client provides MCP roots, those are the allowed folders. Otherwise: the working folder, your home folder, `/Volumes` and `/tmp`, plus any folders in `FOLIO_ALLOWED_DIRS` (colon-separated).
- **Always denied,** whatever the roots say: `~/Library` (except `~/Library/Mobile Documents`, which is iCloud Drive), `~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.config` (including `~/.config/gh`), `~/.kube`, `~/.docker`, the credential files `~/.netrc`, `~/.git-credentials`, `~/.npmrc` and `~/.pypirc`, the shell histories `~/.zsh_history` and `~/.bash_history`, keychains, `/System`, `/usr`, `/etc`, `/bin` and `/sbin`. Writes inside any `.git` folder are denied too.
- **No path tricks.** Paths are resolved with `realpath` (following every symlink, including in output folders that don't exist yet) before they're checked, and compared by path component, case-insensitively. A symlink pointing out of an allowed folder, `..`, and a sibling like `/Users/me/Docs-evil` next to an allowed `/Users/me/Docs` are all refused. The resolved path is what gets used, not the string that was checked.
- **File content is data.** `folio_extract` fences text as untrusted and defuses closing tags inside it; the tool description tells the model not to follow instructions in it.
- **Bounded output.** At most 500 files per call, extract pages of at most 80,000 characters, previews of at most 768 px.
- **Clean stdout.** In `mcp` mode the process keeps a private copy of stdout for JSON-RPC and points file descriptor 1 at stderr, so a stray log line can't corrupt the protocol.
- **Config edits need consent.** `connect` shows the change first (`--print` shows only that), backs files up, writes atomically and touches only the `folio` key.
