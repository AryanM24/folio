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

**Suggest names.** `RenameSheet.suggestNames` is an optional provider, `([URL]) async throws -> [URL: String]`, that returns a new base name per file. The button is hidden while it's `nil`. Suggestions replace `{name}`, so they combine with the counter and other tokens. Folio's on-device intelligence module sets it at launch where it's available; nothing else in the rename code depends on it.

Code: `Sources/FolioAgent/Rename.swift` (`RenameRule`, `RenameFacts`, `BatchRename`, shared with agents), `Sources/Folio/Workspace/RenameSheet.swift` (the sheet), `WorkspaceModel.applyRename` (Undo). Tests: `Tests/FolioAgentTests/RenameTests.swift`.

Agents use `folio_rename` and the CLI `folio rename`; see [AGENTS.md](AGENTS.md#folio_rename).
