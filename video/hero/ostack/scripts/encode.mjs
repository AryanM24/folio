// Encodes the rendered frames and output/mix.wav into the video. Refuses to encode a frame sequence with gaps.
// Usage: node scripts/encode.mjs [--scale 0.5|1|2] [--out output/video-1x.mp4]
import { existsSync } from "node:fs";
import { join } from "node:path";
import { FPS, FRAMES, TOTAL } from "../edit/timeline.js";
import { arg, fail, OUT, pad, rate } from "./lib/config.mjs";
import { ffmpeg } from "./lib/ffmpeg.mjs";

const scale = arg("scale", "1"), dir = join(OUT, "frames", scale), out = arg("out", join(OUT, `video-${scale}x.mp4`));
const missing = Array.from({ length: FRAMES }, (_, f) => f).filter((f) => !existsSync(join(dir, `f${pad(f)}.jpg`)));
if (missing.length) fail(`${missing.length} of ${FRAMES} frames are missing (first: ${missing[0]}). Run node scripts/render.mjs --scale ${scale}.`);
if (!existsSync(join(OUT, "mix.wav"))) fail("No output/mix.wav. Run node scripts/mix.mjs first.");
const started = Date.now();
await ffmpeg(["-framerate", rate(FPS), "-i", join(dir, "f%06d.jpg"), "-i", join(OUT, "mix.wav"), "-map", "0:v", "-map", "1:a",
  "-c:v", "libx264", "-preset", Number(scale) >= 2 ? "slow" : "medium", "-crf", Number(scale) >= 2 ? "15" : "16", "-tune", "film",
  "-pix_fmt", "yuv420p", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
  "-c:a", "aac", "-b:a", "256k", "-movflags", "+faststart", "-t", TOTAL.toFixed(3), out]);
console.log(`encoded ${FRAMES} frames in ${((Date.now() - started) / 1000).toFixed(1)}s → ${out}`);
