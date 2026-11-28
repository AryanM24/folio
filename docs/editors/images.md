# Image editor

`Sources/FolioImage` is a layered photo editor for PNG, JPEG, HEIC, TIFF, GIF, BMP, WebP, camera RAW, PSD, ICO, ICNS, OpenEXR, Radiance HDR, TGA, PBM, APNG, HEICS and SVG files, plus its own `.folioimage` packages. You can adjust, grade, crop, select, retouch, add layers, mark up and export. Every edit can be undone, and saving never stacks up compression loss.

## The model: original + recipe

```
ImageDocument
├── source: SourceImage        original bytes, a ≤2048 px proxy, the full decode (lazy, then kept)
├── recipe: EditRecipe         geometry, adjustments, tone, filter, cut-out, layers, guides,
│                              markup, RAW and HDR settings, strip-metadata
└── assets: InMemoryAssetStore pixels the layers refer to: pasted images, paint, patches, masks, LUTs
```

- The editor never changes the original's pixels. `EditRecipe` (version 2) is a `Codable`, `Sendable` value; undo puts the previous one back (`ImageDocument.setRecipe(_:actionName:undoManager:)`). Version 1 recipes (Folio 0.1) still decode, with defaults for the new fields.
- `RenderPipeline` is a pure Core Image function of source, recipe and assets. `composite` builds the graph and `rasterize` turns it into pixels. The canvas and saving use the same graph, so the preview shows what will be saved.
- Order: RAW develop → cut-out → auto-enhance → adjustments → tone → filter → layer stack → flip, turn, straighten, crop → vignette → resize (Lanczos) → markup → flatten. Layers sit in source pixels, so crop and rotation apply to the whole document.
- Upscale is the one edit that replaces the original: the edits so far are baked into a new base image, as one undo step.

### Undo and autosave

Changes go through `ImageEditorModel.commit(_:_:)`, one undo step each. A drag uses `live(_:)` while it moves and `endLive(_:)` to record one step. A registered undo marks the document dirty and NSDocument autosaves. The recipe and source sit behind a `Mutex`, not in `@Published`: SwiftUI documents must be `Sendable`, and `init` and `fileWrapper` run off the main actor. `objectWillChange` fires before every change.

## Window

- **Tool rail** (left): twelve tools in four groups. Press a tool's key to pick it; press it again to cycle its variants. Right-click a tool for the variant list.
- **Context bar** (top): the tool's options, then compare (press and hold), zoom, Info and Export.
- **Inspector** (right): Adjust, Tone, Filters and Layer tabs. Crop and Markup take the inspector over, with a Done button.
- **Layers panel** (under the inspector; drag the handle to resize): thumbnails, mask thumbnails, visibility, lock, drag to reorder, and the photo at the bottom.
- **Status bar:** pixel size (and the output size after crop or resize), the pixel and color under the pointer, the tool's hint, and zoom.

### Canvas

An `MTKView` renders the Core Image graph for the visible area only. Zoom runs from 2 % to 3200 %. Pinch and ⌥- or ⌘-scroll zoom at the pointer; the menu zooms keep the center. Scroll pans; a two-finger double-tap toggles fit and 100 %. Pixels are drawn nearest-neighbour once each is bigger than two points, and the pixel grid shows once each is eight points (800 %). Screens with headroom get extended range, so HDR highlights aren't clipped. The layers below the selected one are cached as one intermediate. When you zoom past the proxy, a full-resolution pass follows 300 ms after you stop.

## Tools

| Tool | Key | What it does |
| --- | --- | --- |
| Move | V | Select a layer and drag it. Corner handles scale (⇧ frees the ratio), edges stretch, the knob rotates (⇧ snaps to 15°), ⌘-drag a corner for perspective. Arrows nudge 1 px, ⇧ 10 px. Snaps to guides and the document's edges and middle |
| Select | M | Rectangle, ellipse, lasso, polygon lasso, magic wand (tolerance, contiguous, sample all layers), color range (fuzziness), subject, sky. ⇧ adds, ⌥ subtracts, ⇧⌥ intersects |
| Crop | C | Handles, aspect presets (free, original, square, 4:5, 4:3, 3:2, 16:9, 9:16), straighten ±45°, turn, flip, and resize (pixels, or 25/50/75/100 %) |
| Retouch | J | Clone, heal, spot heal, remove, blur, pixelate, redact, red-eye. ⌥-click sets the clone source, ⇧-drag makes a rectangle, a click spot-heals or fixes an eye. Size, hardness, opacity, sample all layers, fill the selection |
| Brush, Eraser | B, E | Paint on a paint layer; size, hardness, opacity |
| Text | T | Adds a text layer; size in the context bar |
| Shape | U | Rectangle, ellipse, line, arrow, polygon, star, speech bubble |
| Gradient | G | Linear, radial, angular, diamond, reflected |
| Eyedropper | I | Sets the tool color; in the Tone tab it picks the white-balance neutral |
| Hand, Zoom | H, Z | Pan and zoom. Hold Space for the hand at any time |

`[` and `]` change the brush size.

## Inspector

- **Adjust:** exposure, brightness, contrast, highlights, shadows, saturation, vibrance, warmth, tint, sharpness, noise reduction and vignette, plus auto-enhance (frozen as data from `CIImage.autoAdjustmentFilters`, so preview, file and reopened session agree).
- **Tone:** histogram (on the GPU, `CIAreaHistogram`), presets, white balance (temperature, tint, pick neutral, auto), curves and levels per channel, HSL in eight bands, color balance for shadows, midtones and highlights, channel mixer, and a LUT (`.cube` 1D or 3D up to 128³, or `.3dl`) with strength.
- **Presets:** eight built-in looks (Soft Contrast, Matte, Warm Film, Teal and Orange, Cool Morning, Golden Hour, Classic B&W, Faded B&W). **Save Current Look…** writes JSON to `~/Library/Application Support/Folio/Image Presets`. A preset carries sliders, tone (never white balance) and filter, never geometry.
- **Filters:** twelve looks (Vivid, Warm, Cool, Chrome, Fade, Instant, Process, Transfer, Tonal, Mono, Noir, Silvertone) with a strength slider.
- **Layer:** name, opacity, fill, blend mode, clip to the layer below, lock, the content's own settings, transform, mask (enable, invert, remove) and effects.
- **Markup** (⌥⌘6): pen, highlighter, arrow, rectangle, ellipse and text, with Select to move an item. Markup is drawn last, so filters never tint it.

## Layers

Kinds: pixels (an image from a file, a paste, baked paint), text (Core Text runs, area text, text on a path, gradient fill), shape, solid or gradient fill, paint, adjustment (adjustments, tone, a filter, blur or pixelate), retouch and group. Groups are pass-through or isolated.

- **Blend modes:** Photoshop's 27, computed in gamma-encoded sRGB by runtime Metal kernels, with Core Image built-ins as the fallback.
- **Masks:** from a selection (recomputed from the spec, never stored as pixels), painted pixels, a vector path or a luminance range, with feather and density.
- **Effects:** drop shadow, stroke and outer glow. Fill fades the layer but not its effects.
- **Commands:** new, duplicate, delete, group and ungroup, merge down, rasterize, flatten, reorder, show and hide, lock. Each is one undo step.

## Selections and retouch

`SelectionRenderer` rasterizes every shape with add, subtract and intersect, then expand, smooth, edge refine, feather and invert. Wand, color range, subject and sky are worked out at proxy size and scaled up, so the preview and the full-size mask agree. Subject uses Vision foreground and person segmentation, with saliency as the fallback; sky is a heuristic. Marching ants come from `VNDetectContoursRequest`. Selections can be saved and loaded.

Retouch strokes are stored as data and re-rendered, except spot heal and remove: their fill (`PushPullFill` for flat color, `PatchMatch` for texture) is computed once and kept as an asset. Red-eye finds pupils with Vision face landmarks. Redaction is always a hard, opaque fill; **Auto-Redact** covers faces, text or barcodes. **Upscale** (1.5× or 2×) uses VideoToolbox super resolution in 512 px tiles where the Mac has it, and Lanczos ("Standard") otherwise.

## Menus and shortcuts

`ImageCommands` adds **Image**, **Layer**, **Select** and **Filter** menus, disabled unless an image editor is in the key window. Every tool is also in **Image › Tools** as ⌃⌘ plus its key.

| Command | Shortcut |
| --- | --- |
| Zoom in / out / actual size / fit / to selection | ⌘+ ⌘− ⌘0 ⌘9 ⌥⌘0 |
| Rulers / guides / snap to guides / pixel grid | ⌥⌘R ⌘; ⇧⌘; ⌘' |
| Image size (opens the crop tool) | ⌥⌘I |
| Rotate left / right | ⌘L ⌘R |
| Show Adjust, Tone, Filters, Layer, Crop, Markup | ⌥⌘1 … ⌥⌘6 |
| Live Text / pick color (copies hex, sets the markup color) | ⌥⌘T / ⌥⌘C |
| Compare with original | hold `\`, or hold the context-bar button |
| Copy image / Export… / Info | ⇧⌘C / ⇧⌘E / ⌘I |
| Reset all edits | ⇧⌘R |
| New paint layer / duplicate / group / ungroup / merge down | ⇧⌘N ⌘J ⌘G ⇧⌘G ⌘E |
| Bring forward / send backward / hide / lock layer | ⌘] ⌘[ ⌘, ⌘/ |
| Select all / deselect / inverse / subject | ⌘A ⌘D ⇧⌘I ⌥⌘S |
| Auto-enhance / remove background | ⌥⌘E / ⇧⌘K |
| Delete layer (markup item in the Markup tab) | ⌫ |
| Deselect, or leave the crop tool | Esc |

Menu only: trim transparent edges, flip, upscale, clear guides, rasterize, flatten, blend mode, add mask from selection, sky, color range, modify (expand, contract, feather, smooth), refine edge, save and load selection, filter looks, looks as adjustment layers, fix red-eye, auto-redact, and the remove-metadata switch.

## Saving

| Situation | What is written |
| --- | --- |
| Nothing that changes pixels (guides only, say) | The original bytes, untouched |
| Only "Remove location and metadata" | A metadata-only rewrite, no recompression |
| An animation saved as GIF, APNG or HEICS | Every frame with the edits applied, keeping delays and loop count |
| A gain-map HEIC or JPEG | The gain map, rebuilt from the edited HDR render |
| A PQ or HLG still | 16 bits per channel, so the encoding survives |
| Anything else | A full-resolution render in the file's own format, metadata kept, orientation reset to "up". JPEG quality 0.92, HEIC 0.85 |
| Transparency saved as JPEG or BMP | Flattened onto white |
| WebP, SVG | Not writable. A banner offers **Export as PNG**, and `fileWrapper` throws a plain-language error if asked anyway |
| `.folioimage` | A package: `document.json` (the recipe), `original.<ext>`, `assets/`, and `preview.heic` for Finder and Quick Look |

Each save renders from the in-memory original, so the tenth autosave of a JPEG is as good as the first (`SaverTests.repeatedSavesDoNotCompound`). With a redaction, a package or PSD keeps only the flattened render, so nothing under the redaction can be recovered.

### Continuing to edit after reopening (`EditSessionStore`)

After writing an edited file, Folio records three things in `~/Library/Application Support/Folio/Image Sessions`, keyed by the SHA-256 of the bytes it wrote: the recipe (`sessions/<hash>.json`), the assets it refers to (`assets/`), and one pristine copy of the original (`originals/`). Opening a file whose bytes match restores all three, so you can keep adjusting or choose Reset All without another generation of loss.

Why a content hash and not an `app.folio.recipe` extended attribute: a `FileWrapper` can't carry xattrs; NSDocument's safe-save copies the old file's xattrs onto the new one, so a recipe would go stale as soon as another app saved the file; and many copy and sync paths strip xattrs. A hash can't go stale, and it survives renames and moves.

- Each save deletes the previous session for that document.
- Sessions are pruned after 30 days or beyond 2 GB, then originals and assets no session refers to are deleted.
- With "Remove location and metadata" on, or a redaction, no session is stored, because the pristine copy would still hold what you removed.

## Export

The Export popover (⇧⌘E) offers PNG, JPEG, HEIC, AVIF, TIFF, Photoshop, JPEG 2000, OpenEXR and GIF, minus any this Mac can't write. Lossy formats get a quality slider (40–100 %). Size: original, long edge, percentage, or a file size, which lowers quality first and then pixels. Also: remove metadata, **Apply Look to Other Images…** (this image's sliders, tone and filter, with these settings), **Export Frames…** for animations (numbered PNGs), Copy and Share.

Photoshop export is layered: 8-bit RGB, layer names, blend modes, opacity and visibility, plus the flattened composite. Adjustment, retouch, clipped and pass-through layers are merged with what's below them; markup becomes the top layer.

## Tools (`ImageTools.all`)

| id | What it does |
| --- | --- |
| `image.convert` | Copies as PNG, JPEG, HEIC or TIFF, with a quality option |
| `image.resize` | Copies with a longest side of 1024, 2048, 3000 or 4096 px |
| `image.removeBackground` | A transparent PNG of the subject |
| `image.stripMetadata` | Copies without GPS, EXIF, IPTC and XMP, losslessly where the format allows |
| `image.export` | Copies in any export format, size (original, 1024, 2048 or 4096 px), quality, keeping or removing metadata |
| `image.applyPreset` | Applies a built-in look and saves edited copies, in the same or another format |

Outputs are written next to each input, never overwriting. The work runs off the Swift concurrency pool. The byte-in, byte-out helpers live in `ImageToolOps`.

## For developers

- `make test` runs `FolioImageTests`: recipe and geometry, crop and canvas math, markup, the pipeline, layers and blend modes, layer commands, selections, retouch, tone, formats, base replacement, codecs, saving, sessions and tools.
- `PerformanceTests.opening24MegapixelJPEGIsFast` checks that opening a 24 MP JPEG (session lookup plus proxy decode) takes under 500 ms, and opening plus the first preview under 900 ms. It prints the slider-frame and full-decode times too. `FOLIO_PERF_IMAGE=<photo.jpg>` times a real photo.
- `FOLIO_PERF_LAYERS=1` enables `LayerPerformanceTests`: a three-layer composite at 2048 × 2048 must have a median under 30 ms.
- In debug builds, `FOLIO_IMAGE_DEMO=crop|filters|markup|edited|cutout|layers|selection|tone|popovers` puts the editor into that state for `scripts/snapshot.sh`. `popovers` renders the Info and Export popovers to PNG files in `FOLIO_SNAPSHOT_DIR`.

## Known gaps

- RAW files open with the system's default rendering. The pipeline can develop them through `CIRAWFilter` (`EditRecipe.raw`), but the editor has no RAW controls yet.
- There is no control for HDR saving: gain maps and PQ/HLG are always kept when the source has them.
- Bipolar sliders (−100…100) fill from the left edge, because `HeroSlider` has no centered-fill mode.
- Markup text is edited in the inspector, not on the canvas, and markup items can be moved but not resized.
- Photoshop export bakes masks into layer alpha and ignores Resize.
- Animated images decode every frame at once, so very long animations use a lot of memory.
- WebP and SVG open and export, but can't be saved in place.
