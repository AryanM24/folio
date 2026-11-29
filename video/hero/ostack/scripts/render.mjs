// Captures every frame with headless Chrome. Renders split only at shot cuts: each shot is drawn start to finish by
// one fresh browser, so a held frame never depends on what another page drew first. One shot at a time by default.
// Usage: node scripts/render.mjs [--scale 0.5|1|2] [--from <s>] [--to <s>] [--jobs <n>]
//        node scripts/render.mjs --check    report edit/style.json and missing files, render nothing
import { chromium } from "playwright-core";
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { FPS, FRAMES, SHOTS } from "../edit/timeline.js";
import { CAPTURES, VIEWPORT } from "../edit/capture.js";
import { arg, fail, flag, launchOptions, OUT, pad } from "./lib/config.mjs";
import { openFramePage } from "./lib/browser.mjs";
import { startServer } from "./lib/server.mjs";
import { footageShots, footageStamp } from "./lib/stamp.mjs";
import { loadCutaways, reportStyle } from "./lib/style.mjs";

// The page cannot reach the terminal, so what the style draws and what it cannot is reported here.
await reportStyle();
if (flag("check")) process.exit(0);

const scale = Number(arg("scale", "1")), jobs = Math.max(1, Number(arg("jobs", "1")));
const first = Math.max(0, Math.round(Number(arg("from", "0")) * FPS));
const last = Math.min(FRAMES - 1, arg("to") === undefined ? FRAMES - 1 : Math.round(Number(arg("to")) * FPS));

// Never reuse old inputs: footage must be prepared for this exact edit, captures for this exact capture list.
const cutaways = await loadCutaways();
if (footageShots().length || cutaways.some((c) => c.video)) {
  const stamp = join(OUT, "footage", String(scale), "stamp.json");
  if (!existsSync(stamp) || readFileSync(stamp, "utf8") !== footageStamp(scale, cutaways)) fail(`The footage frames do not match edit/timeline.js${cutaways.length ? " and edit/cutaways.json" : ""}. Run: node scripts/prepare.mjs --scale ${scale}`);
}
if (SHOTS.some((s) => s.kind === "ui")) {
  const manifest = join(OUT, "ui", "manifest.json");
  if (!existsSync(manifest) || JSON.parse(readFileSync(manifest, "utf8")).stamp !== JSON.stringify({ VIEWPORT, CAPTURES })) {
    fail("The UI captures do not match edit/capture.js. Run: node scripts/capture.mjs");
  }
}
const dir = join(OUT, "frames", String(scale));
mkdirSync(dir, { recursive: true });
// Clear the frames this run replaces, so a stale frame can never end up in the video.
for (const name of readdirSync(dir)) {
  const f = Number(name.match(/^f(\d+)\.jpg$/)?.[1] ?? -1);
  if (f >= first && f <= last) rmSync(join(dir, name));
}
const chunks = SHOTS.map((shot) => {
  const a = Math.max(first, Math.round(shot.at * FPS)), b = Math.min(last, Math.round(shot.end * FPS) - 1);
  return { shot: shot.id, frames: b >= a ? Array.from({ length: b - a + 1 }, (_, i) => a + i) : [] };
}).filter((c) => c.frames.length);
const server = await startServer();
const total = chunks.reduce((n, c) => n + c.frames.length, 0), started = Date.now();
let done = 0;
const queue = [...chunks];
await Promise.all(Array.from({ length: Math.min(jobs, chunks.length) }, async () => {
  for (let chunk = queue.shift(); chunk; chunk = queue.shift()) {
    const browser = await chromium.launch(launchOptions());
    const frame = await openFramePage(browser, server, scale);
    await frame.warm(chunk.frames[0] / FPS);
    for (const f of chunk.frames) {
      await frame.draw(f / FPS);
      writeFileSync(join(dir, `f${pad(f)}.jpg`), await frame.capture("jpeg"));
      if (++done % 100 === 0) console.log(`${done}/${total} frames, ${((Date.now() - started) / done).toFixed(0)} ms each`);
    }
    await browser.close();
  }
}));
server.close();
console.log(`rendered ${total} frames (${chunks.length} shots) to ${dir} in ${((Date.now() - started) / 1000).toFixed(1)}s`);
