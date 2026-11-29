# Image editor

`Sources/FolioImage` is a layered, non-destructive image editor for PNG, JPEG, HEIC, AVIF, TIFF, GIF, BMP, WebP, camera RAW, SVG and its own `.folioimage` packages. It has layers with blend modes, masks and effects; selections, including subject and sky; curves, levels, HSL and LUTs; retouching and on-device upscaling; text, shapes, gradients and brushes; perspective correction; and export to every format macOS can write. Every edit can be undone, and saving never stacks up compression loss.

## The model: original + recipe + assets

```
ImageDocument
├── source: SourceImage    original bytes, a ≤2048 px proxy, the full decode (lazy, then kept)
├── recipe: EditRecipe     geometry, adjustments, tone, filter, cut-out, layers, guides,
│                          RAW settings, HDR policy, perspective, canvas margins, strip-metadata
└── assets: AssetStore     pixel blobs the recipe refers to by SHA-256 (pasted images,
                           baked paint, retouch fills, masks, LUTs)
```

- The editor never changes pixels. `EditRecipe` is a `Codable`, `Sendable` value; undo puts the previous recipe back (`ImageDocument.setRecipe(_:actionName:undoManager:)`). Pixels that can't be re-derived cheaply are immutable assets, so undo and autosave only ever copy hashes.
- `RenderPipeline.composite` builds a Core Image graph for `(source, recipe, assets, scale)`; `rasterize` turns it into pixels. The canvas uses the graph directly on the GPU; saving renders it at full size inside `fileWrapper`, off the main thread.
- Pipeline order: RAW develop and perspective → cut-out → auto-enhance → adjustments → tone → filter → **layer stack** (source pixels) → flip, turn, straighten, crop, canvas margins → vignette → resize (Lanczos) → flatten for the format.
- Layers live in source pixels, before geometry, so crop, rotation and straightening apply to the whole document and layers stay glued to the content.
- Perspective correction (`EditRecipe.perspective`, four corners in unit coordinates of the original) is applied first. `SourceImage.corrected(_:)` returns a cached, corrected view of the original (proxy, full decode, RAW develop and HDR variant), and the editor, pipeline, saver and PSD writer all work in that view. Layers, selections and crops therefore stay affine; they are in pixels of the corrected picture. Changing the correction (`EditRecipe.setPerspective`) maps each layer's corners through old view → original → new view and stores them as the layer's perspective quad, so layers stay on their content.
- Auto-enhance is stored as data (`[FilterSpec]`), and ML results (retouch fills, upscales) as assets, so the preview, the saved file and a reopened session always agree.

### Undo and autosave

All changes go through `ImageEditorModel.commit(_:_:)`, one undo step. A drag uses `live(_:)` while it moves and `endLive(_:)` to record the gesture as one step. Text typing works the same way. A registered undo marks the document dirty, and NSDocument autosaves about a second later.

The document keeps its recipe behind a `Mutex`, not in `@Published`: SwiftUI documents must be `Sendable`, and their `init` and `fileWrapper` run off the main actor. `objectWillChange` fires before every change, so SwiftUI still refreshes.

### Markup from 0.2

0.2 kept markup (pen, highlighter, arrow, rectangle, ellipse, text) in `EditRecipe.markup`. When such an image opens, `EditRecipe.migrateMarkup()` turns each item into a shape or text layer on top of the stack (the highlighter becomes a 40 % multiply layer), so the Text, Shape and Brush tools and the Layers panel edit everything. This isn't an undo step and doesn't touch the file until the next edit. The one visible difference: layers sit under the vignette, while markup was drawn over it. The pipeline still draws un-migrated markup, so recipes written by 0.2 render as before anywhere else.

## Saving

| Situation | What is written |
| --- | --- |
| Nothing changed (guides only, say) | The original bytes, untouched |
| Only "Remove location and metadata" | A metadata-only rewrite (`CGImageDestinationCopyImageSource`), no recompression |
| Anything else | A full-resolution render in the file's own format, metadata kept, orientation reset to "up". JPEG quality 0.92, HEIC 0.85 |
| Transparency in a JPEG or BMP | Flattened onto white. Export as PNG to keep it |
| Animated GIF, APNG, HEICS | Every frame with its delay and the loop count. Frames decode one at a time and are rendered and written one at a time |
| HDR (gain map or PQ/HLG) | With `HDRPolicy.keepIfPresent`, the gain map is rebuilt from the edited HDR render (HEIC, JPEG) or the PQ/HLG encoding is kept at 16 bits |
| WebP, RAW, SVG | macOS can't write them, so a banner offers Export, and `.folioimage` keeps the layers |
| `.folioimage` | A package: `document.json` (the recipe), the original, `assets/`, and `preview.heic` for Finder |

Each save renders from the in-memory original, so the tenth autosave of a JPEG has the same quality as the first (`SaverTests.repeatedSavesDoNotCompound`).

### Continuing to edit after reopening (`EditSessionStore`)

After writing an edited file, Folio records the recipe, a pristine copy of the original and the assets the recipe uses, keyed by the SHA-256 of the exact bytes it wrote, in `~/Library/Application Support/Folio/Image Sessions/`. Opening a file whose bytes match restores everything, so you can keep adjusting or Reset All without another generation of loss.

Why not an extended attribute? `ReferenceFileDocument` returns a `FileWrapper`, which can't carry xattrs; NSDocument's safe-save copies the old file's xattrs onto the new one, so a recipe stored that way would go stale when another app saved the file; and many copy and sync paths strip xattrs. A content hash can't go stale, and survives renames and moves.

Housekeeping and privacy:

- Each save deletes the previous session for that document. Sessions are pruned after 30 days, or when originals exceed 2 GB.
- With "Remove location and metadata" on, or any redaction in the recipe, no session is stored: the pristine original would still hold what was removed. A redacted `.folioimage` or PSD keeps only the flattened render.

## Features

The window has a tool rail on the left, a canvas with a floating context bar, the inspector (Adjust, Tone, Filters, Layer) over the Layers panel on the right, and a status bar with the size, zoom, and the pixel and color under the pointer.

- **Canvas:** Metal (`MTKView` + `CIRenderDestination`), rendering only the visible area, with cursor-anchored zoom, a pixel grid past 800 %, EDR on screens with headroom, rulers and guides with snapping, and the layers below the selected one cached while you edit it.
- **Tools** (single keys, ⌃⌘ + key in the menu): Move (V), Select (M: rectangle, ellipse, lasso, polygon, magic wand, color range, subject, sky), Crop (C), Retouch (J: clone, heal, spot heal, remove, blur, pixelate, redact, red-eye), Brush (B), Eraser (E), Text (T), Shape (U), Gradient (G), Eyedropper (I), Hand (H), Zoom (Z). Press a key again to cycle its variants.
- **Brush and eraser:** strokes are data on a paint layer (size, hardness, opacity, flow, eraser), drawn as dabs, and stored in the layer's own space, so a moved, scaled or grouped paint layer paints where you draw. Tablet pressure (`NSEvent.pressure`) sets the dab size or opacity, or nothing, as chosen in the brush context bar; mice and trackpads count as full pressure. On a pixel layer the eraser records its strokes in `Layer.erasure` and the compositor cuts them out, so the image asset never changes. Every 50 strokes the layer (or its erasure) bakes into a pixel asset in the same undo step.
- **Layers:** pixels, text, shapes, solid and gradient fills, adjustment, retouch, paint and groups (pass-through or isolated). 27 blend modes, opacity and fill, clipping masks, masks from selections, pixels, vectors or luminosity, drop shadow, stroke and outer glow. Groups nest: the panel indents their children under a disclosure chevron, and dragging a row puts the layer above the row it lands on, in that row's group, keeping its place on the canvas. The Layer inspector types position (the top-left of the layer's box), scale and rotation (both about its center).
- **Adjust and Tone:** RAW develop for camera RAW files (exposure, white balance, boost, shadows, contrast, tone mapping, sharpening, noise and moiré reduction, HDR headroom; camera defaults show as Auto) and Keep HDR for HDR and RAW files, at the top of Adjust; 12 sliders; curves, levels, HSL, color balance, channel mixer, white balance (eyedropper), `.cube` LUTs with strength, presets, live histogram.
- **Crop:** handles, rule of thirds, aspect presets, straighten, rotate, flip, resize. Dragging a handle past the picture's edge adds canvas margins (an overshoot under 1 % snaps back); dragging back in removes them. **Perspective:** Adjust corners drags four handles over the original; Auto asks Vision for the most prominent rectangle (a page, a sign, a screen).
- **Canvas Size** (Image menu): width, height and a nine-point anchor. Growing adds transparent margins (`EditRecipe.canvasMargins`, in cropped pixels), which turn and flip with the picture; shrinking crops. A resize keeps its scale.
- **SVG:** drawn into pixels on open. An unedited SVG asks how many pixels to draw on its long side (presets 1024 to 8192, any value 16 to 16,384), and Image › SVG Size… asks again at any time. After edits it's one undo step: the recipe's source-pixel values (layer transforms and quads, selection masks, effects, retouch strokes, blur and pixelate sizes, guides, margins) are scaled to the new size (`EditRecipe.scaled(by:)`).
- **Export:** PNG, JPEG, HEIC, AVIF, TIFF, Photoshop (layered), JPEG 2000, OpenEXR and GIF; quality; size by long edge, percentage or target file size; metadata; color profile (keep, sRGB or Display P3, converted and embedded, for still and animated images alike); Apply Look to Other Images; Export Frames for animations; Copy and Share.
- **Print:** File › Print (⌘P) or Image › Print Image… prints the edited image flattened at full size, fitted and centered; the print panel sets paper, orientation and scale. A responder installed between the editor window and its controller answers `printDocument(_:)`, since SwiftUI documents can't print.
- **Smart features:** auto-enhance, remove background, Live Text, red-eye, auto-redact faces, text or barcodes, and 1.5× / 2× upscale (VideoToolbox super resolution on macOS 26, Lanczos otherwise).

### Shortcuts

| Command | Shortcut |
| --- | --- |
| Zoom in / out / actual size / fit / to selection | ⌘+ ⌘− ⌘0 ⌘9 ⌥⌘0, pinch |
| Rotate left / right | ⌘L ⌘R |
| Show Adjust / Tone / Filters / Layer / Crop | ⌥⌘1 … ⌥⌘5 |
| Rulers / guides / snap / pixel grid | ⌥⌘R ⌘; ⇧⌘; ⌘' |
| New paint layer / duplicate / group / ungroup / merge down | ⇧⌘N ⌘J ⌘G ⇧⌘G ⌘E |
| Bring forward / send backward | ⌘] ⌘[ |
| Deselect / inverse / select subject | ⌘D ⇧⌘I ⌥⌘S |
| Auto-enhance / remove background | ⌥⌘E ⇧⌘K |
| Live Text / pick color | ⌥⌘T ⌥⌘C |
| Compare with original | hold `\` |
| Copy image / Export… / Info | ⇧⌘C ⇧⌘E ⌘I |
| Print | ⌘P |
| Reset all edits | ⇧⌘R |
| Brush size | [ ] |
| Nudge the layer | arrows, ⇧ for 10 px |

## Tools (`ImageTools.all`)

| id | What it does |
| --- | --- |
| `image.convert` | Saves copies as PNG, JPEG, HEIC or TIFF, with a quality option |
| `image.resize` | Shrinks copies to a maximum long edge (1024–4096 px) using ImageIO's fast thumbnail decode |
| `image.removeBackground` | Writes a transparent PNG of the subject |
| `image.stripMetadata` | Removes GPS, EXIF, IPTC and XMP, losslessly when the format allows |
| `image.export` | Copies in any format, size and quality, with or without metadata |
| `image.applyPreset` | Applies a saved look (sliders, tone, filter) to many images |

The byte-in, byte-out helpers live in `ImageToolOps` and are tested directly.

## Performance

Measured on this Mac with a release build (`PerformanceTests`, `FOLIO_PERF_IMAGE=<photo.jpg>`), using a 24 MP, 12 MB JPEG with sensor-like noise:

| Step | Time |
| --- | --- |
| Open (session-hash lookup + proxy decode) | 110 ms |
| First preview render | 55 ms |
| One slider frame (exposure + filter) | 26 ms |
| Full decode | 127 ms, in the background after first paint |
| Three-layer composite at 2048² (`FOLIO_PERF_LAYERS`) | under 30 ms |

When you zoom past the proxy's resolution, a full-resolution render follows 300 ms after you stop interacting, so dragging stays smooth.

## Testing and checking screens

- `make test` runs the `FolioImageTests` suites: recipe and geometry math, crop, layers and blend modes, selections, tone, retouch, formats, saving, sessions, tools, and the integration suite (markup migration, paint in layer space, erasing pixel layers, perspective and layers following it, canvas size, nested moves and group thumbnails, transform fields, RAW controls, SVG size and scaled edits, lazy frames, print routing, still and animated export profiles).
- In debug builds, `FOLIO_IMAGE_DEMO=crop|filters|markup|edited|cutout|layers|selection|tone|popovers` puts the editor into that state for `scripts/snapshot.sh`. `popovers` also renders the Info and Export popovers to PNG files.

## Known gaps

- Bipolar sliders (−100…100) fill from the left edge, because `HeroSlider` has no centered-fill mode.
- Text is edited in the Layer inspector, not inline on the canvas.
- Pen tilt and rotation aren't read, only pressure. The eraser works on paint and pixel layers; text, shape and fill layers need rasterizing first.
- When a perspective correction changes, layers follow the content, but retouch strokes, fills and layer masks keep their pixel positions, and pixel and vector masks don't follow a layer's perspective quad.
- Re-drawing an edited SVG larger resamples pixel layers and baked paint, so they look softer than the vector art.
- RAW lens correction and highlight recovery have no controls, and an Auto slider sits at a nominal position because the camera's own value isn't read.
