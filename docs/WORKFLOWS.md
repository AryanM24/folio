# Workflows

Features that work on many files at once, or on their own in the background. Each follows Folio's file rules: nothing is overwritten, nothing is deleted (the Trash, with Undo, is as far as it goes), and only folders you chose are touched.

## Batch rename

Select two or more items in the workspace and choose **Rename** (⌥⌘R, the context menu's *Rename N Items…*, or the rename button in the selection bar). One item still renames in place.

The sheet has:

- **Name**, a template for the new base name. The extension is always kept. *Insert token* adds any of these:

  | Token | Becomes |
  | --- | --- |
  | `{name}` | The old name, after find and replace |
  | `{n}`, `{n:3}` | A counter, optionally zero-padded (`001`), from *Start at* |
  | `{parent}` | The folder's name |
  | `{created}`, `{modified}`, `{today}` | Dates, `2026-11-28` by default; add a format such as `{created:yyyyMMdd}` |
  | `{captured}` | When a photo was taken (EXIF), else the creation date |
  | `{pages}` | A PDF's page count |
  | `{duration}` | Audio or video length, as `45s`, `1m05s` or `1h02m05s` |
  | `{ext}` | The extension, without the dot |

- **Find** and **Replace with**, applied to the old name before the template. Plain text ignores case; *Regular expression* allows patterns and `$1` in the replacement.
- A live before and after list. A name that's taken (on disk or by another file in the batch) shows *Taken*, and an unusable one (empty, a leading dot, "/" or ":", an unknown token) shows *Invalid*. Both are skipped, never forced.

**Rename** moves only the files marked to change, checks each target again just before moving, and registers the whole batch as one Undo (Edit › Undo, or Undo in the toast).

**Suggest names.** `RenameSheet.suggestNames` is an optional provider, `([URL]) async throws -> [URL: String]`, that returns a new base name per file. The button is hidden while it's `nil`. Suggestions replace `{name}`, so they combine with the counter and other tokens. Folio's on-device intelligence module sets it at launch (`AppDelegate`) where it's available, which means macOS 26 with Apple Intelligence on ([editors/intelligence.md](editors/intelligence.md#suggest-names-for-the-rename-sheet)); nothing else in the rename code depends on it.

Code: `Sources/FolioAgent/Rename.swift` (`RenameRule`, `RenameFacts`, `BatchRename`, shared with agents), `Sources/Folio/Workspace/RenameSheet.swift` (the sheet), `WorkspaceModel.applyRename` (Undo). Tests: `Tests/FolioAgentTests/RenameTests.swift`.

Agents use `folio_rename` and the CLI `folio rename`; see [AGENTS.md](AGENTS.md#folio_rename).

## Auto-optimize copied images and screenshots

Off by default. Switch either on in the menu-bar shelf (the Folio glyph), under *Auto-optimize*, or in *Settings › Automation*:

- **Copied images.** While Folio is open, it checks the clipboard's change count twice a second. When a new image is copied (PNG, JPEG, or TIFF, which becomes PNG), it runs the engine's *balanced* compress in a scratch folder and puts the smaller image back on the clipboard. If the result isn't smaller, or something else was copied meanwhile, the clipboard is left alone. Copied files, and anything an app marks concealed or transient (password managers), are never touched. Images over 64 MB are skipped.
- **New screenshots.** Watches the folder macOS saves screenshots to (the Screenshot app's choice in `com.apple.screencapture`, else the Desktop). A new PNG, JPEG or HEIC marked as a screen capture is compressed; if it gets smaller, the original goes to the Trash and the smaller file takes its name. Screenshots that were there before the switch went on are left alone.

The shelf lists the last five results. **Undo** on a clipboard result puts every item and type the clipboard held back (the original is kept in memory until the next optimization). Undo on a screenshot moves the smaller file to the Trash and puts the original back. Nothing is ever deleted. While the shelf or the Automations view is open, the latest result is also on that window's Edit › Undo.

Code: `Sources/Folio/Automation/AutoOptimizer.swift` (`AutoOptimizer`, `ClipboardImage`, `ScreenshotFile`), `AutoOptimizeSection.swift` (the switches, shared with the workspace). Tests: `Tests/FolioTests/AutoOptimizeTests.swift`.

**Hotkey.** *Settings › Automation › Optimize the clipboard with ⌃⌥⌘O*, off by default, optimizes the image on the clipboard on demand, in any app, whether or not *Copied images* is on (same rules and Undo; it beeps when there's no image). It uses Carbon's `RegisterEventHotKey`, so it needs no Accessibility permission (`GlobalHotKey.swift`). The shortcut is fixed.

## Watched folders with rules

A small Hazel. Open **Automations** in the workspace sidebar (or *Rules…* in the menu-bar shelf) and choose **New rule**, which asks for the folder to watch. A rule is:

- **A folder**, chosen in an open panel, optionally with its subfolders. Folders inside `~/Library` and system folders are refused, using the same deny list as agents (`PathPolicy`), even if `Rules.json` is edited by hand.
- **Conditions**, all of which must hold: kind (`image`, `movie`, `audio`, `pdf`, `text`, `archive`, or any UTType), extension (`png, jpg`), name pattern (`Invoice *.pdf`, ignoring case), larger or smaller than some MB, older than some days, or a Finder tag. Folders, hidden files and partial downloads (`.download`, `.crdownload`, `.part`) never match.
- **Actions**, run in order: run any catalog tool (its outputs land next to the file; *Options…* sets the same options as running the tool by hand, saved in the rule, except passwords, which a rule never stores), move to a folder you choose (under a free name, never over another file), add a Finder tag, or move to the Trash. There is no delete action.

The editor shows a **live preview**: the files in the folder that match right now, recalculated as you edit. *Save rule* leaves those files alone and handles new ones as they arrive; *Save and run on N files* handles them now too.

**How it runs.** One FSEvents stream (`FSEventsWatcher`) covers every enabled rule's folder, recursively. A new or changed file is read twice, a second apart, and handled only once its size has settled, so downloads and copies finish first. Each rule handles a given file once per session (tracked by file number, so a move doesn't make it new), and tool outputs are never picked up by rules, so a rule can't loop on its own results.

**Undo.** Saving, removing and switching rules off or on are undoable with Edit › Undo in the workspace window, and so is adding or removing a row, changing the folder or a tool's options in the editor (typing has the text field's own Undo). Every run is listed under *Activity* with what it did, and the latest run is also on Edit › Undo while the Automations view is open. **Undo** reverses the steps, last first: the file moves back (unless its old name was taken since, in which case it stays put and the run says so), tags come off, and a tool's outputs go to the Trash.

**Storage.** Rules are JSON in `~/Library/Application Support/Folio/Rules.json` (`FOLIO_RULES_FILE` overrides it). A file that can't be read is copied to `Rules.json.unreadable` before anything new is saved.

**When rules run.** While Folio is open, including when only the menu-bar shelf is (closing every window doesn't quit Folio). There's no login-item helper yet: assembling and signing a second bundle in `Contents/Library/LoginItems` from the Makefile was judged too fragile for this change, so after a restart rules start when Folio does. Events that happen while Folio is closed aren't replayed; *Save and run* on the rule catches up.

Code: `Sources/Folio/Automation/FolderRules.swift` (model, matcher, store), `FSEventsWatcher.swift`, `FolderAutomation.swift` (running and Undo), `AutomationsView.swift` (the view, the rule editor, the shelf row). Tests: `Tests/FolioTests/FolderRulesTests.swift`, including a real FSEvents round trip.
