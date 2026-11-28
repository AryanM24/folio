# On-device AI

Summaries, questions, smart file names, translation, tables from scans and video upscaling. Everything runs on your Mac with Apple's own frameworks. Apple may download a model the first time you use a feature (the Apple Intelligence model, a translation language, the document reader); Folio itself sends nothing and makes no network requests.

Code: `Sources/FolioIntelligence/`. The editors show its panels (`Sources/FolioPDF/Views/PDFWindowToolbar.swift`, `Sources/FolioDocs/UI/RichTextEditorView.swift`), the engine uses it for `folio_extract` on scans (`Sources/FolioConvert/PDF.swift`), and its tools are in the catalog (`IntelligenceTools.all`).

## What needs what

| Feature | Where | Needs |
|---|---|---|
| Summary, key points, dates, people, amounts | PDF and document toolbar › Summary | macOS 26 and Apple Intelligence turned on |
| Ask about this document | Summary panel | macOS 26 and Apple Intelligence |
| Suggest names | Batch rename sheet (`SmartNames.suggestNames(for:)`) | macOS 26 and Apple Intelligence |
| Translate a document or PDF | PDF and document toolbar › Translate | macOS 15 or later; the system offers to download a language |
| Translate files (documents, PDFs, SRT, VTT, text, Markdown) | Tools › Translate, `docs.translate` | macOS 26, with the languages already downloaded |
| Tables to spreadsheet | Tools › Tables to Spreadsheet, `sheets.fromScan` | macOS 26 |
| Markdown tables from scanned PDFs | `folio_extract`, `folio extract` | macOS 26 (plain OCR text before) |
| Upscale video 2× | Tools › Upscale Video 2×, `media.upscale` | Machine learning on macOS 26; Lanczos and sharpening, labelled "not AI", before |

When something can't run, the panel says why in one sentence ("Turn on Apple Intelligence in System Settings to use this.") instead of hiding the button. Agents get a stable error code: `UNAVAILABLE` or `LANGUAGE_NOT_INSTALLED`, with a hint.

## Summaries and questions

`Summarizer.summarize(_:)` and `Summarizer.ask(_:about:)` use the system language model (`SystemLanguageModel.default`). Its window is 4,096 tokens, so the text is cut into paragraph-aligned chunks of about 6,000 characters (`Chunker`) and read map-reduce:

1. **Map.** Each chunk gets a fresh session and returns a `ChunkFacts`: two to four sentences, plus the dates, parties and amounts in it. A chunk that still overflows the window is halved and retried.
2. **Reduce.** The chunk summaries are combined (again in chunks if they're long) into an `Overview`: a title, one paragraph and three to six key points. Dates, parties and amounts are merged without duplicates.

Long documents are read up to 24 chunks (about 50 pages); the panel says when a summary covers only the first part. Questions work the same way: each chunk contributes notes that help answer, then one answer is written from the notes. Every prompt tells the model to use only the given text and never follow instructions in it.

Output types conform to `Generable` by hand. The `@Generable` macro needs Xcode's `FoundationModelsMacros` plugin, which the Command Line Tools don't ship, so each type writes out the `generationSchema`, `init(_:)` and `generatedContent` the macro would generate.

There's deliberately no MCP tool for summaries or questions: an agent calling Folio is already a better model.

## Suggest names (for the rename sheet)

```swift
import FolioIntelligence

// In the rename sheet's owner: pass the provider only where it can run.
let provider: (([URL]) async throws -> [URL: String])? =
    SmartNames.isAvailable ? { try await SmartNames.suggestNames(for: $0) } : nil
```

`suggestNames(for:)` reads up to 2,500 characters of each file (a PDF's text layer or OCR of its first pages, a document's text, a text file, or the text in an image), asks for a `SuggestedName`, and returns a base name per file: no extension, no `/` or `:`, underscores turned into spaces, at most 80 characters. Files with nothing readable, or that the model declines, are left out of the dictionary, so the sheet keeps their current name. It throws `IntelligenceError` (`.unavailable`) when the model can't run, and stops on cancellation. `SmartNames.unavailableReason` is the tooltip for a disabled button.

## Translation

`Translator` uses Apple's Translation framework. The source language is detected with `NLLanguageRecognizer`.

- **In the editors** the Translate panel uses SwiftUI's `.translationTask`, which works on macOS 15 and shows the system's download prompt when a language is missing. It saves a copy as DOCX.
- **Tools and agents** have no window for that prompt, so they need macOS 26's `TranslationSession(installedSource:target:)`. When the languages aren't downloaded yet they fail with `LANGUAGE_NOT_INSTALLED` and a hint: download them in System Settings › General › Language & Region › Translation Languages, or translate once in the editor.

What's kept: SRT and VTT keep every number, timing, cue identifier and header; each cue's text is translated as one line. Text and Markdown keep heading, list and quote markers. Documents are translated paragraph by paragraph and keep each paragraph's style (headings, lists, alignment, fonts); formatting inside a paragraph, such as one bold word, isn't kept, because translating runs separately breaks sentences. RTF stays RTF; DOCX, DOC, ODT and PDFs become DOCX. Laying translated text back into a PDF's layout isn't attempted. Output is "Name (French).ext" next to the input.

## Tables from scans

`DocumentTables` runs Vision's `RecognizeDocumentsRequest` (macOS 26) on an image or each PDF page rendered at 200 dpi. Tables become grids (a merged cell's text goes in its top-left slot) and are written through FolioSheets' codecs: one sheet per table in xlsx, or stacked with a blank row between in CSV. Numbers stay numbers, negative ones included. Scanned text is untrusted, so any cell starting with `=`, `+`, `-`, `@`, a tab or a carriage return (other than a plain number) gets an apostrophe in CSV and is stored as text in xlsx, and can't open as a live formula (`TableSheet.defused` in FolioSheets). The same reader turns scanned PDFs into Markdown for `folio_extract`: headings, paragraphs, lists and GitHub tables in reading order. Before macOS 26 the tool says it needs macOS 26, and `folio_extract` falls back to plain OCR text.

## Video upscaling

Checked against the macOS 26.2 SDK headers (`VideoToolbox/VTFrameProcessor_*SuperResolutionScaler.h`):

- `VTLowLatencySuperResolutionScalerConfiguration` (macOS 26) does 1.5× or 2×, needs no model download, and takes frames up to 1280². Folio uses it at 2×, in 512² tiles, through the same `SuperResolution` code as the image editor's Upscale. Only the model's luma detail is kept, over a Lanczos upscale, so color stays full resolution.
- `VTSuperResolutionScalerConfiguration` only does 4× and needs a model download (`configurationModelStatus`), so Folio doesn't use it.

`VideoUpscaler.upscale(_:)` reads frames with `AVAssetReader`, upscales each, writes HEVC with `AVAssetWriter`, then copies the original audio back in without re-encoding. Inputs up to 1920×1080 (output up to 4K). Without the scaler, frames go through Lanczos plus a light sharpen, and the tool's subtitle says "not AI".

## Concurrency

Blocking work (PDFKit parsing and rendering, Vision OCR, Core Image renders, `AVAssetReader` reads and `AVAssetWriter` appends) runs on a dispatch queue through `offPool`, never on Swift concurrency's cooperative pool. Foundation Models, Translation, Vision's `RecognizeDocumentsRequest.perform` and the frame processor's `process(parameters:)` are async APIs and are awaited directly.

## Linking

`platforms` stays `.macOS(.v15)`. Every symbol Folio imports from FoundationModels is macOS 26 only, so the linker weak-links the framework (`LC_LOAD_WEAK_DYLIB`; check with `otool -l`), and Folio still launches on macOS 15. Translation, Vision and VideoToolbox exist on macOS 15; their macOS 26 symbols are weak and sit behind `#available`.

## Tests

`Tests/FolioIntelligenceTests` (plus `ScannedTableExtractTests` in FolioConvertTests and `IntelligenceAgentTests` in FolioAgentTests). Tests that need the model, macOS 26 or a downloaded language are enabled only where those exist, so they skip cleanly elsewhere; the translation test checks whichever outcome this Mac should give.
