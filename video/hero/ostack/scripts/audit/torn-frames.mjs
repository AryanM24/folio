// Checks the encoded video: it has exactly as many frames as the timeline, and no torn or flashed frame (a frame
// whose bottom band jumps away from both neighbours while they agree). Real cuts come from the timeline; a ugc
// video's flashes, fades and punch-ins are meant to jump, so their frames are skipped too.
// Usage: node scripts/audit/torn-frames.mjs [--video output/video-1x.mp4]
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { CUTS, FPS, FRAMES } from "../../edit/timeline.js";
import { arg, FF, OUT } from "../lib/config.mjs";
import { FORMAT, loadCutaways, loadStyle } from "../lib/style.mjs";

const plan = FORMAT === "ugc" ? (await loadStyle())?.plan : null;
const meant = [...CUTS.map((c) => [c - 0.2, c + 0.2]), ...(plan?.events ?? []).map((e) => [e.at - Math.max(0.2, e.seconds), e.at + Math.max(0.2, e.seconds)]),
  ...(plan?.toggles ?? []).map((t) => [t - 0.2, t + 0.2]),
  // A cutaway starts and ends on a hard cut.
  ...(await loadCutaways()).flatMap((c) => [[c.at - 0.2, c.at + 0.2], [c.end - 0.2, c.end + 0.2]])];

const video = arg("video", join(OUT, "video-1x.mp4"));
const W = 64, H = 6, N = W * H;
const raw = spawnSync(FF, ["-v", "error", "-i", video, "-vf", `crop=iw:ih*0.1:0:ih*0.9,scale=${W}:${H},format=gray`, "-f", "rawvideo", "-"], { maxBuffer: 1 << 30 }).stdout;
const frames = Array.from({ length: Math.floor(raw.length / N) }, (_, i) => raw.subarray(i * N, (i + 1) * N));
const diff = (a, b) => a.reduce((sum, v, i) => sum + Math.abs(v - b[i]), 0) / N;
const torn = [];
for (let i = 1; i < frames.length - 3; i++) {
  const t = i / FPS;
  if (meant.some(([a, b]) => t > a && t < b)) continue;
  for (const k of i >= 3 ? [1, 3] : [1]) {
    if (diff(frames[i], frames[i - k]) > 12 && diff(frames[i], frames[i + k]) > 12 && diff(frames[i - k], frames[i + k]) < 6) { torn.push(`${i} (${t.toFixed(2)}s)`); break; }
  }
}
const complete = frames.length === FRAMES;
console.log(`${frames.length} of ${FRAMES} frames, ${torn.length} torn${torn.length ? `: ${torn.slice(0, 20).join(", ")}` : ""}`);
if (torn.length || !complete) process.exit(1);
