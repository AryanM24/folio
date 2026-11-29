// Finds where a clip may be cut, from the audio itself (word timings can be 0.35s off and merge words), and suggests
// keep ranges for edit/timeline.js. Two thresholds over the speech band (300–3400 Hz): loud (noise floor + 13 dB)
// finds pauses between phrases; silent (floor + 6 dB) bounds where a cut may fall. Word endings trail quietly, so a pause
// is cut only if it lasts at least 0.8s loud to loud and holds at least 0.5s of true silence; the cut sits inside it.
// Usage: node scripts/pauses.mjs <clip file in media/clips/>
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { FF, MEDIA, fail } from "./lib/config.mjs";

const file = process.argv[2];
if (!file) fail("Usage: node scripts/pauses.mjs <clip file in media/clips/>");
const STEP = 0.01;
const raw = spawnSync(FF, ["-v", "error", "-i", join(MEDIA, "clips", file), "-vn", "-af", "pan=mono|c0=0.5*c0+0.5*c1,highpass=f=300:p=2,lowpass=f=3400",
  "-ar", "16000", "-f", "s16le", "-"], { maxBuffer: 2 ** 30 }).stdout;
if (!raw?.length) fail(`No audio in media/clips/${file}.`);
const samples = new Int16Array(raw.buffer, raw.byteOffset, Math.floor(raw.byteLength / 2)), db = [];
for (let i = 0; i + 160 <= samples.length; i += 160) {
  let e = 0;
  for (let j = i; j < i + 160; j++) e += (samples[j] / 32768) ** 2;
  db.push(10 * Math.log10(e / 160 + 1e-12));
}
const floor = [...db].sort((a, b) => a - b)[Math.floor(db.length * 0.2)];
const peak = (i, r) => Math.max(...db.slice(Math.max(0, i - r), i + r + 1));
const runs = (flags) => {
  const out = [];
  for (let i = 0; i < flags.length;) {
    if (!flags[i]) { i++; continue; }
    let j = i;
    while (j < flags.length && flags[j]) j++;
    out.push([i * STEP, j * STEP]);
    i = j;
  }
  return out;
};
const speech = runs(db.map((_, i) => peak(i, 1) > floor + 13)).filter(([a, b]) => b - a >= 0.08);
const quiet = runs(db.map((_, i) => peak(i, 2) < floor + 6));
const gaps = speech.slice(1).map(([a], i) => [speech[i][1], a]);
const silenceIn = ([a, b]) => quiet.map(([x, y]) => [Math.max(a, x), Math.min(b, y)]).filter(([x, y]) => y > x).sort((p, q) => (q[1] - q[0]) - (p[1] - p[0]))[0];
const cuts = [], kept = [];
for (const gap of gaps) {
  if (gap[1] - gap[0] < 0.8) continue;
  const s = silenceIn(gap);
  if (!s || s[1] - s[0] < 0.5) { kept.push(gap); continue; }
  cuts.push([s[0] + 0.08, s[1]]);
}
// Start 0.07s before the first word; hold 0.4s after the last sound, so a reel loops cleanly.
const first = speech[0]?.[0] ?? 0, last = speech.at(-1)?.[1] ?? db.length * STEP;
const tail = quiet.find(([x, y]) => x >= last && y - x >= 0.2)?.[0] ?? last;
const keep = [];
let from = Math.max(0, first - 0.07);
for (const [a, b] of cuts) { keep.push([+from.toFixed(2), +a.toFixed(2)]); from = b; }
keep.push([+from.toFixed(2), +Math.min(db.length * STEP, tail + 0.4).toFixed(2)]);
const f2 = (v) => v.toFixed(2);
console.log(`noise floor ${f2(floor)} dB; first word ${f2(first)}s; last sound ${f2(last)}s`);
console.log(`pauses of 0.3s or more: ${gaps.filter(([a, b]) => b - a >= 0.3).map(([a, b]) => `${f2(a)}–${f2(b)}`).join(", ") || "none"}`);
for (const g of kept) console.log(`  not cut ${f2(g[0])}–${f2(g[1])}: a word tail or breath, not enough true silence`);
console.log(`suggested keep: ${JSON.stringify(keep)} (${f2(keep.reduce((n, [a, b]) => n + b - a, 0))}s)`);
