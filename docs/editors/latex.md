# LaTeX editor (`FolioLaTeX`)

`.tex` files open in a three-part window: outline, files and problems on the left, the source in
the middle, the compiled PDF on the right. Everything runs on the Mac and works offline.

## Compiling

- **Engines.** Folio bundles no TeX: TeX Live is GPL and Folio is MIT. It uses what's installed:
  `latexmk` from MacTeX or BasicTeX first (pdfLaTeX, XeLaTeX for `fontspec`/`unicode-math`,
  LuaLaTeX for `luacode`, or `% !TEX program = …`), then Tectonic. On a Mac with neither, the
  PDF pane offers to set up Tectonic 0.17.0 (MIT, a single 22 MB binary). The prompt says what is
  downloaded and from where (github.com/tectonic-typesetting/tectonic, checked against a pinned
  SHA-256) and that Tectonic later fetches packages from relay.fullyjustified.net. Nothing is
  fetched before you agree. Tectonic runs `--only-cached` until you allow package downloads once.
- **Why Tectonic as the fallback:** one self-contained binary with no installer or admin
  password, MIT licensed, reruns and BibTeX built in, and it fetches only the packages a
  document uses, so a fresh Mac goes from nothing to a PDF in one click.
- **Live.** The document recompiles 1.2 s after you stop typing (*LaTeX › Compile While Typing*),
  or with ⌘↩. Builds go to `~/Library/Caches/Folio/LaTeX/<name>-<hash>/`, so the project folder
  stays clean; *Export PDF* saves a copy. A recompile keeps your place in the PDF.
- **Projects.** A file with `% !TEX root = main.tex`, or one that another file in its folder
  `\input`s, compiles from that root. The Files tab lists the project folder; double-click opens a
  file in Folio.
- **Bibliographies.** latexmk runs BibTeX or biber as needed; Tectonic runs BibTeX itself.
- **Safety.** Each compile runs in a macOS sandbox (`sandbox-exec`): in the home folder and on
  other disks it reads only the project (only its own files when it sits right in Desktop,
  Documents or Downloads), the build folder and TeX's settings, and writes only the build folder.
  TeX Live's caches are private to each build, and Tectonic's package cache is writable only
  after you allow downloads. Also no shell escape, no `latexmkrc` (it's Perl), LuaLaTeX with
  `--safer`, and TeX Live's paranoid file access, so compiling a downloaded project can't run
  code or read your other files.

## SyncTeX

Double-click (or ⌘-click) the PDF to jump to the source line. ⇧⌘J, ⌘-click in the source, or the
viewfinder button in the PDF header scrolls the PDF to the caret's line and marks it for a
moment. `SyncTeX.swift` reads `.synctex(.gz)` directly.

## Problems

`TeXLog` reads the log (pdfTeX, XeTeX, LuaTeX and Tectonic, with `-file-line-error` or
without) into problems pinned to file and line, in plain English with TeX's own words kept for
searching. They show:

- as a proofreader's mark in the gutter and a dotted underline;
- as a short note at the end of the line;
- in the Problems tab, where each one jumps to its line and offers a quick fix when there is one:
  add the package a command or environment comes from, change a misspelled command
  (`\sectoin` → `\section`), fix a reference or citation key to the nearest existing one, or
  insert a missing `\end{…}`.

Overfull and underfull boxes are layout notes, hidden unless you ask for them.

## Writing

- **Highlighting** is incremental like the code editor's: only visible lines are colored, from a
  per-line lexer state that knows math and verbatim spans.
- **Autocomplete** opens after `\` plus a letter, inside `\begin{`, `\ref{` (labels from every
  file of the project, with what they point at), `\cite{` (keys from the `.bib` files, with
  authors, year and title) and `\input{`/`\includegraphics{` (project files). ⌃Space opens it
  anywhere. Snippets select their first placeholder; Tab moves to the next.
- **Typing helpers.** `{` and `$` pair and wrap selections; Return after `\begin{env}` adds the
  `\end{env}`; Return after an `\item` starts the next one.
- **Matching.** The brace or `\begin`/`\end` partner of the one at the caret is highlighted.
- **Folding.** Chevrons in the gutter fold sections and environments; *Fold All Sections*
  (⌃⌥⌘←) and *Unfold All* (⌃⌥⌘→). Folding hides text in layout only, so saving, undo, search and
  SyncTeX see the real document.
- **Spell check** reads prose only: commands, math, labels, keys, options and comments are skipped.
- **Math preview.** Hover over math, or press ⌃⌘M, for a typeset preview drawn natively
  (`MathRender`, STIX Two Math, about a millisecond) before the compile finishes.
- **Equation editor** (⌥⌘E): type or tap symbols, see it typeset live, insert display or inline
  math. With the caret in math it edits that formula. *From Screenshot* reads a pasted or chosen
  picture with Vision on the Mac and turns Unicode math into LaTeX (`x²` → `x^2`, `√` → `\sqrt`);
  stacked fractions and matrices need checking, so the result opens in the editor, not the file.
- **Table builder** (⌥⌘T): a grid with column alignment, booktabs rules, a caption and a label;
  writes aligned, readable source and adds `\usepackage{booktabs}` if needed.
- **Templates:** article, report, thesis, Beamer slides, letter, CV and homework. Each compiles
  as is. New files from the workspace start from the article template.
- **Word count** in the status bar counts the document body, not commands, math or comments.
- **Versions.** *File › Revert To* browses every saved version (NSDocument).

## Accessibility

- Every control has a VoiceOver label; the editor, completion list, problems and outline are
  reachable by keyboard, and every command is in the *LaTeX* menu with its shortcut.
- VoiceOver announces compile results and the highlighted completion; rendered math has a
  spoken description ("x squared plus 1").
- The editor follows Folio's font size setting and ⌘+ / ⌘−. Colors meet 4.5:1 in light and dark and get stronger with Increase Contrast;
  problems are never shown by color alone (a mark, an underline and words).
- Reduce Motion turns off the sidebar, popover and tile animations.

## Speed

A 100-page paper (about 6 000 lines) opens and lays out in a few hundred milliseconds and
types at about 2 ms per keystroke in a debug build (`LaTeXPerformanceTests`). Structure, word
count and the project's labels are parsed off the main thread after a pause.

## Agents

`folio_latex` and `folio latex` compile or check a document and return problems as data. See
[AGENTS.md](../AGENTS.md#folio_latex).
