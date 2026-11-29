# Folio for Raycast

Three [script commands](https://github.com/raycast/script-commands) that hand files to Folio:

| Command | What it does |
| --- | --- |
| **Convert with Folio** | Opens the Convert panel for the files selected in Finder. Type a format (`png`, `pdf`, `mp4`…) to preselect it. |
| **Open in Folio** | Opens the selected file in Folio's editor. |
| **Search Folio** | Opens the workspace with ⌘K search filled in. |

To add them, open Raycast › Settings › Extensions › **+** › *Add Script Directory* and choose this folder. Raycast asks once for permission to control Finder.

Each command opens a `folio://` link (see `Sources/Folio/Automation/FolioLink.swift`), so Folio shows what it will do and nothing runs, overwrites or deletes until you confirm. Nothing leaves your Mac.

The same links work from Alfred (*Run Script* or *Open URL*), Shortcuts (*Open URLs*) and Terminal (`open 'folio://search?q=invoice'`). For a conversion with no prompt, Shortcuts' *Run Shell Script* can call the CLI: `~/.local/bin/folio convert "$@" --to jpeg`.
