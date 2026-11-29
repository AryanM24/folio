# Launch video

Made with ostack's launch-videos playbook: a launch film, a reel or a product demo. Every frame is a pure function of
time: `page/` draws one complete frame for any second (footage or product UI, glass, headlines, end card), headless Chrome captures each frame, and ffmpeg
encodes them with the mix. One timeline (`edit/timeline.js`) drives the picture, the sound and the audits.

Nothing in `media/` or `output/` is committed.

## Generated UGC

The `ugc` starter has no sample footage or product claims. In its folder, initialize the local project:

```bash
node scripts/ugc.mjs init . --mode talking-head --budget-micros 0
node scripts/ugc.mjs ingest . --file <reference.mp4> --role reference --id reference
node scripts/ugc.mjs plan .
node scripts/ugc.mjs status .
```

`template-remake` starts a reference-driven remake; `react` is a manually planned reaction edit. A zero budget
permits planning and local imports. After the user approves paid work, set its ceiling with
`node scripts/ugc.mjs budget . --approved-micros <total>`; it cannot be lower than spent plus held funds. Discover and
inspect a public o11 tool, save its exact inputs, and quote one stage before submitting it:

```bash
node scripts/ugc.mjs generate . --stage hook --tool <tool-id> --input <input.json> --quote-max-micros <maximum>
node scripts/ugc.mjs generate . --stage hook --tool <tool-id> --input <input.json> --approve-max-micros <maximum>
node scripts/ugc.mjs resume . --stage hook
```

Without the approval maximum, `generate` quotes only. The approved call uses the existing o11 sign-in and must
fit the remaining project budget. Keep `ugc/project.json`, `ugc/journal.jsonl` and `ugc/receipts/`; recover the
same invocation after interruption instead of starting an untracked replacement. Use
`attach . --stage <id> --invocation <existing-id>` to adopt a call already made for this video without generating again.
An existing task run can be retained with `init ... --run-id <UUID>`.

`shots . --file <plan.json>` writes `edit/timeline.js` from imported asset IDs. Its input is
`{width,height,fps,shots:[{id,assetId,from,to,keep?}],headlines?:[]}`. Retain previous accepted takes in the project.
`captions . --file <words.json> --shot <shot-id>` imports `{words:[{word,start,end}]}` or
`{words:[{text,start,end}]}` in that shot's source clock, writes its word timings and visible caption group,
and preserves other shot groups. Omit `--shot` only for output-clock timings. Run `node scripts/speech.mjs`
after importing words, then use the existing prepare/mix/render/encode/audit commands below.

Keep raw media local and out of shared playbook files. Authorized generation can send the selected reference
files through the selected service and inspected storage. Record access and expiry; keep local output bytes.

## Layout

```
edit/        what the video is (edit these)
  brand.js     name, mark, font, call to action, background, canvas size
  timeline.js  shots, headlines, narration, music
  scenes.js    glass components on each shot's open side
  capture.js   product UI states to capture (product demos)
  speech.js    spoken phrase timings (written by scripts/speech.mjs)
core/        timeline placement and easing, shared by the page and the scripts
page/        draws one frame: frame.js, headlines.js, overlays.js, ui-shot.js, end-card.js, primitives.js, styles.css
scripts/     prepare, pauses, capture, speech, sound-effects, mix, render, encode;
             audit/ stillness, overlap, torn-frames, sound, words
media/       your source files: clips/, narration/, words/, brand/, music.wav, auth.json
output/      everything generated
```

## Setup

```bash
bun install        # or npm install: just playwright-core
```

You also need ffmpeg on your PATH (or `FFMPEG=<path>`) and Google Chrome (or `CHROME=<path>`).

## Make it

```bash
node scripts/pauses.mjs <clip>           # where a clip may be cut (reels)
node scripts/prepare.mjs --scale 0.5     # footage frames, clip audio, a reel's head line
node scripts/capture.mjs                 # product UI states (product demo)
node scripts/speech.mjs                  # phrase timings from media/words/
node scripts/sound-effects.mjs
node scripts/mix.mjs
node scripts/render.mjs --scale 0.5      # review size; --from/--to re-render part
node scripts/encode.mjs --scale 0.5      # output/video-0.5x.mp4
```

Render the full size (`--scale 1`, or `2` for 4K from a 1920×1080 layout) only when the user approves the review cut.

## Audit before anyone sees it

| Check | Command | Pass |
| --- | --- | --- |
| Nothing jitters | `node scripts/audit/stillness.mjs` | 0 moving |
| Layout | `node scripts/audit/overlap.mjs` | 0 layout problems |
| Frames | `node scripts/audit/torn-frames.mjs --video <file>` | every frame, 0 torn |
| Sound | `node scripts/audit/sound.mjs` | −14 LUFS, true peak ≤ −1 dBFS, left = right |
| Words (videos with cuts) | `node scripts/audit/words.mjs` | every kept word heard |

Then look: one frame per second as a contact sheet, and full-size crops of every glass component over its real footage.

## Score a remake against its reference

`node scripts/match.mjs compare --reference <file> --ours <file>` writes `match/r<n>/pair.jpg` (the reference above, yours below), measured differences and a rubric to fill. `node scripts/match.mjs score` records the round in `match/ledger.json` and names the largest gap. Either file can be a still, so a first frame can be matched before a clip is bought.
