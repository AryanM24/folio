// Turns the filmed clips into what the renderer and mixer read: one JPEG per output frame for every footage shot
// (output/footage/<scale>/<shot>/), and each shot's own audio, cut on the same frames (output/audio/<shot>.wav).
// Reels also get the speaker's head line on every frame (output/head/<shot>.json). Always rebuilt from scratch.
// Usage: node scripts/prepare.mjs [--scale 0.5|1|2]
import { existsSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { FPS, WIDTH, HEIGHT, LAYOUT } from "../edit/timeline.js";
import { arg, fail, MEDIA, OUT, rate, ROOT } from "./lib/config.mjs";
import { ffmpegSync, probe } from "./lib/ffmpeg.mjs";
import { headLines } from "./lib/head-line.mjs";
import { footageShots, footageStamp } from "./lib/stamp.mjs";
import { loadCutaways } from "./lib/style.mjs";
import { cutawayFrames } from "../core/cutaways.js";

const scale = Number(arg("scale", "1"));
const [w, h] = [Math.round(WIDTH * scale), Math.round(HEIGHT * scale)];
const dir = join(OUT, "footage", String(scale));
rmSync(dir, { recursive: true, force: true });
for (const folder of ["audio", "head"]) mkdirSync(join(OUT, folder), { recursive: true });
for (const shot of footageShots()) {
  const file = join(MEDIA, "clips", shot.file);
  if (!existsSync(file)) fail(`Missing ${file}. Put the clip in media/clips/ or fix the file name in edit/timeline.js.`);
  const info = probe(file);
  const end = Math.max(...shot.ranges.map((r) => r.to));
  if (end > info.duration + 0.05) fail(`Shot "${shot.id}" runs to ${end.toFixed(2)}s but ${shot.file} is ${info.duration.toFixed(2)}s.`);
  if (info.fps && Math.abs(info.fps - FPS) > 0.01) console.warn(`${shot.file} is ${info.fps} fps and the timeline is ${FPS.toFixed(3)}: frames are resampled to the timeline.`);
  const out = join(dir, shot.id);
  mkdirSync(out, { recursive: true });
  // Picture: each kept range, numbered on from the last, so a cut is one frame to the next. Phones' rotation is
  // applied by ffmpeg; a source of another shape is centre-cropped to fill the canvas.
  let start = 0;
  for (const r of shot.ranges) {
    ffmpegSync(["-ss", String(r.from), "-i", file, "-t", (r.to - r.from).toFixed(3), "-an",
      "-vf", `fps=${rate(FPS)},scale=${w}:${h}:force_original_aspect_ratio=increase:flags=lanczos,crop=${w}:${h},tpad=stop_mode=clone:stop=4`,
      "-frames:v", String(r.frames), "-q:v", "2", "-start_number", String(start), join(out, "f%06d.jpg")]);
    start += r.frames;
  }
  // Sound: the camera's own audio, untouched (no denoise, no EQ), cut at the same frames with 6ms fades at each join
  // so the cuts never click. The mix centres and level-matches it.
  if (info.audio) {
    const parts = shot.ranges.map((r, i) => {
      const len = r.frames / FPS;
      return `[0:a]atrim=${r.from.toFixed(5)}:${(r.from + len).toFixed(5)},asetpts=PTS-STARTPTS,afade=t=in:d=0.006,afade=t=out:st=${(len - 0.006).toFixed(5)}:d=0.006[p${i}]`;
    });
    ffmpegSync(["-i", file, "-filter_complex", `${parts.join(";")};${parts.map((_, i) => `[p${i}]`).join("")}concat=n=${parts.length}:v=0:a=1[a]`,
      "-map", "[a]", "-ar", "48000", "-c:a", "pcm_s24le", join(OUT, "audio", `${shot.id}.wav`)]);
  }
  if (LAYOUT === "reel" && shot.kind === "clip") writeFileSync(join(OUT, "head", `${shot.id}.json`), JSON.stringify(headLines(out, WIDTH, HEIGHT)));
  console.log(`${shot.id}: ${start} frames at ${w}×${h}, ${shot.ranges.length} range(s)${info.audio ? ", audio" : ", no audio"}`);
}
// Video cutaways: one frame per output frame of the stretch they cover, filling the canvas or at the inset's width.
// A clip shorter than its stretch holds its last frame. Its sound is not used: the speaker keeps talking.
const cutaways = await loadCutaways(), clips = {};
mkdirSync(dir, { recursive: true });
for (const c of cutaways.filter((c) => c.video)) {
  const file = join(ROOT, c.file);
  if (!existsSync(file)) fail(`Missing ${c.file}, named by cutaway ${c.index} in edit/cutaways.json.`);
  const out = join(dir, `cutaway-${c.index}`), frames = cutawayFrames(c, FPS);
  mkdirSync(out, { recursive: true });
  const even = (n) => Math.max(2, Math.round(n / 2) * 2), iw = even(c.width * w);
  const fit = c.mode === "full" ? `scale=${w}:${h}:force_original_aspect_ratio=increase:flags=lanczos,crop=${w}:${h}` : `scale=${iw}:-2:flags=lanczos`;
  // A clip with transparency is kept as PNG frames so its alpha survives; everything else is JPEG.
  const ext = c.alpha ? "png" : "jpg";
  ffmpegSync(["-ss", String(c.start), "-i", file, "-an", "-vf", `fps=${rate(FPS)},${fit}${c.alpha ? ",format=rgba" : ""},tpad=stop_mode=clone:stop=-1`, "-frames:v", String(frames), ...(c.alpha ? [] : ["-q:v", "2"]), "-start_number", "0", join(out, `f%06d.${ext}`)]);
  const size = probe(join(out, `f000000.${ext}`));
  clips[c.index] = { frames, aspect: size.width / size.height };
  console.log(`cutaway ${c.index}: ${frames} frames from ${c.file}`);
}
// The shape of each clip is the same at every scale, so the audits (which draw at full size) can read it too.
if (Object.keys(clips).length) writeFileSync(join(OUT, "cutaways.json"), JSON.stringify(clips));
writeFileSync(join(dir, "stamp.json"), footageStamp(scale, cutaways));
console.log(`${footageShots().length} footage shots prepared in ${dir}`);
