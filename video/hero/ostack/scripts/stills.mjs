// Review stills: draws the given output times and saves PNGs plus a contact sheet.
// Usage: node scripts/stills.mjs [--scale 0.5] [--every 4 | --at 1,2.5,9] [--dir output/stills]
import { chromium } from "playwright-core";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { TOTAL } from "../edit/timeline.js";
import { arg, launchOptions, OUT } from "./lib/config.mjs";
import { openFramePage } from "./lib/browser.mjs";
import { startServer } from "./lib/server.mjs";
import { ffmpegSync } from "./lib/ffmpeg.mjs";

const scale = Number(arg("scale", "0.5")), dir = arg("dir", join(OUT, "stills"));
const every = Number(arg("every", "0"));
const times = every ? Array.from({ length: Math.floor(TOTAL / every) + 1 }, (_, i) => +(i * every).toFixed(3)).filter((t) => t < TOTAL) : arg("at", "0").split(",").map(Number);
mkdirSync(dir, { recursive: true });
const server = await startServer();
const browser = await chromium.launch(launchOptions());
const frame = await openFramePage(browser, server, scale);
await frame.warm(times[0]);
const files = [];
for (const t of times) {
  await frame.draw(t);
  const file = join(dir, `t${t.toFixed(2).padStart(6, "0")}.png`);
  writeFileSync(file, await frame.capture("png"));
  files.push(file);
}
await browser.close();
server.close();
const cols = Math.min(4, files.length), rows = Math.ceil(files.length / cols);
ffmpegSync([...files.flatMap((f) => ["-i", f]), "-filter_complex",
  `${files.map((_, i) => `[${i}]scale=480:300[s${i}]`).join(";")};${files.map((_, i) => `[s${i}]`).join("")}xstack=inputs=${files.length}:layout=${files.map((_, i) => `${(i % cols) * 480}_${Math.floor(i / cols) * 300}`).join("|")}:fill=black`,
  "-frames:v", "1", "-y", join(dir, "contact-sheet.png")]);
console.log(`${files.length} stills and contact-sheet.png in ${dir}`);
