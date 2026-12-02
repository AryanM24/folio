# Security

## What Folio does with your files

- The only network request Folio makes on its own is a once-a-day update check with GitHub (turn it off in Settings › General). There is no analytics, telemetry, crash reporting or account, and the check sends nothing about you or your files.
- The agent panel runs only when you ask it something. With a cloud model, your request and the open file go straight from your Mac to the provider you picked (Anthropic, OpenAI, Google or OpenRouter), with your own key, kept in the Keychain. With Ollama or LM Studio nothing leaves your Mac. With a coding CLI (Claude Code, Codex, Gemini), that CLI does what it does with your account. The agent's file tools stay inside the open file's folder.
- An update is installed only if its zip matches the release's `SHA256SUMS.txt` and the app inside is signed with Folio's Developer ID (team `4UMH3T5AWL`). Debug and ad hoc builds never update themselves.
- On-device AI (summaries, smart names, translation, tables from scans, video upscaling) uses Apple's frameworks on your Mac. Apple may download a model the first time you use one of these (the Apple Intelligence model, a translation language, the document reader); Folio itself sends nothing.
- Files are read and written only where you open or save them. Tools write new files next to the files you give them and never modify the originals.
- Agents using Folio's command-line tool or MCP server can never make it read or write `~/Library` (except iCloud Drive), `~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.config`, `~/.kube`, `~/.docker`, `~/.netrc`, `~/.git-credentials`, `~/.npmrc`, `~/.pypirc`, `~/.zsh_history`, `~/.bash_history`, keychains or system folders, whatever folders they're allowed. See [docs/AGENTS.md](docs/AGENTS.md#security-model).
- Signatures you draw are stored in `~/Library/Application Support/Folio/` on your Mac.
- PDF redaction rasterizes the redacted page, so the hidden text and images are actually removed rather than covered. The rest of the page becomes an image too, so text on that page is no longer selectable.

## Sandboxing

Folio runs with the hardened runtime but **without the App Sandbox**. The sandbox would only let Folio write to files you pick in a save panel, which breaks Finder Quick Actions like "Combine PDFs" that save their output next to the inputs. If you'd rather run sandboxed, add `com.apple.security.app-sandbox` and `com.apple.security.files.user-selected.read-write` to `Resources/Folio.entitlements` and rebuild. The editors work, but tools will ask where to save.

## Reporting a vulnerability

Please report security issues privately through [GitHub's private vulnerability reporting](https://github.com/AryanM24/folio/security/advisories/new) rather than in a public issue. Include the macOS version, the Folio version (Folio › About Folio) and, if you can, a file that reproduces the problem. You'll get a reply within a week.

Malformed files are the main attack surface (PDF, docx, xlsx and image parsing). Most parsing is done by Apple frameworks. The XLSX/ODS reader in `Sources/FolioSheets` is Folio's own code, so reports about it are especially welcome.
