# Archives and Preview (FolioArchive, FolioPreview)

Two read-only windows. Neither ever writes to the file it shows.

## Archive window

Opens zip, rar (4 and 5), 7z, tar, tar.gz, tar.bz2, tar.xz, single `.gz`/`.bz2`/`.xz` files, iso, cpio and xar (including `.pkg`). It uses the system libarchive (`/usr/lib/libarchive.2.dylib`) through `Sources/CArchive/shim.h`, so there is no extra dependency.

- **Outline** of every entry with its size and date. Folders the archive only implies are shown too.
- **Quick Look** (Space, double-click or the toolbar) extracts just that entry to a private temporary folder. That folder is deleted when the window closes.
- **Drag out** an entry or folder. It is extracted only when you drop it.
- **Extract all…** and **Extract selected…** ask for a folder. If the archive (or selection) has one top-level item, it lands under its own name. Otherwise everything goes into a new folder named after the archive. Taken names get " 2", like in Finder.
- **Passwords:** a password-protected zip, rar or 7z asks for its password in a sheet. Only the app does this. The CLI and the MCP server never accept passwords and fail with `ENCRYPTED`.

`ArchiveDocument` holds nothing, like `MediaDocument`. `ArchiveModel` reads the URL from the document configuration, and every libarchive call runs on a GCD thread.

### Safety

`LibArchive.extract` (in `Sources/FolioConvert/Archive/LibArchive.swift`) is the only extraction path. The app, `archive.extract` and conversions all use it.

- Entries with an absolute path or a `..` component are left out and reported.
- Symbolic links are created only when their target is relative and has no `..`. Otherwise they are left out. Files are opened with `O_NOFOLLOW`, so nothing is written through a link.
- Bomb limits: at most 200,000 entries, and at most 200 times the archive size, with a 2 GB minimum. Folio stops with `TOO_LARGE` when an archive goes over.
- An encrypted entry without a password stops with `ENCRYPTED` before anything is half-written.
- Every extraction goes to a hidden `.folio-…` folder first and is moved into place only when it finishes.

## Converting and tools

| Source | Targets |
| --- | --- |
| zip, tar, tar.gz, tar.bz2, tar.xz, 7z, iso, cpio, rar, xar | zip, tar, tar.gz, tar.bz2, tar.xz, 7z, iso, cpio, xar |
| gz, bz2, xz (one file) | the same, plus each other |

Converting extracts the archive (with the rules above) and repacks it, so it is lossless. Owners and groups, and links that point outside the archive, are not kept. Converting to the same format recompresses at the highest level. Folio does not write rar (libarchive can't). It writes xar: the system libarchive's `archive_read_data` repeats the previous entry's bytes at the start of every later xar entry, so Folio reads every archive with `archive_read_data_block` instead; that was why xar output looked broken. zstd, lz4 and dmg are not supported.

- `folio inspect` shows the entry and folder counts, the total size, the format and whether the archive is encrypted. `folio extract` lists the entries.
- `archive.extract` (`folio run archive.extract x.zip`) extracts next to the archive.
- There is no "extract to a folder" convert target, on purpose. `Format` is the contract for file formats: its id is the extension, and it carries a content type and a family, which the CLI, the MCP schema, `folio formats` and the site's tables all list. A folder has none of these, and the engine plans names and checks conflicts as `name.ext`. The one folder output the engine has (mbox to eml) is a folder *of* the target format, which an archive's mixed contents aren't. So extraction stays the `archive.extract` tool (Finder Quick Action, Tools, `folio run`, MCP `folio_run`), which already writes a new folder under a free name.
- `archive.create` (`folio run archive.create folder --opt format=zip|tar.gz|tar.xz|7z`) packs files and folders, leaving out `.DS_Store`, `__MACOSX` and `._*`.

## Preview window

For files Folio shows but does not edit: Pages, Numbers, Keynote, PowerPoint, OpenDocument slides, font formats other than the ones below, and EPS. `PreviewView` shows them in `QLPreviewView`. 3D files (usdz, usda, usdc, obj, stl, ply, abc, glTF, glb) get `Model3DView` instead, which you can orbit, zoom and pan.

The toolbar has:

- **Inspect:** kind, size and the facts the engine reads.
- **Convert:** every target the engine offers for the file. The copy is saved next to the original.
- **Open With:** the other apps that open this file.

Illustrator (`.ai`) files open in the PDF editor, because they are PDFs inside when saved with PDF compatibility (the default).

## Font window

ttf, otf, ttc, woff and woff2 open in their own window (`FontDocument`, `FontView` in `Sources/FolioPreview/FontDocument.swift`; `FileKind.font`). It shows every face in the file (several for a `.ttc`) at 48, 24 and 14 pt, with sample text you can change, and has the preview window's Inspect, Convert and Open With, plus:

- **Install:** registers the file with CoreText for your account (`CTFontManagerRegisterFontsForURL`, user scope), so every app sees it, after a restart too. The file isn't copied or changed, so moving it or putting it in the Trash uninstalls it. **Undo** in the status bar, or Edit › Undo, unregisters it. A font that's already installed says so.

