// The jitter check. For every hold (a headline, a glass scene, a still UI camera, the settled end card) it draws six
// consecutive frames alternating across three browser pages with different histories (the worst case of a real
// render) and requires them to be pixel-identical. Footage is hidden, since it moves by design. A ugc video also
// hides its running captions and cut effects, which move by design, and checks each style overlay while it holds.
// Usage: node scripts/audit/stillness.mjs
import { chromium } from "playwright-core";
import { createHash } from "node:crypto";
import { FPS, HEADLINES, SHOT, SHOTS, TOTAL } from "../../edit/timeline.js";
import { sceneWindows } from "../../page/overlays.js";
import { endSettled } from "../../page/end-card.js";
import { launchOptions } from "../lib/config.mjs";
import { openFramePage } from "../lib/browser.mjs";
import { startServer } from "../lib/server.mjs";
import { FORMAT, loadStyle } from "../lib/style.mjs";

// Layers that move on purpose in a ugc video. Other formats keep every layer in the check, as before.
const moving = FORMAT === "ugc" ? ["captions", "fx", "styled"] : [];
const holds = [];
// Never past the last frame: a headline or card that holds to the end is checked up to it.
// A cutaway is picture, like footage: wherever the footage is hidden, so is it.
const add = (name, t0, t1, hide) => { const end = Math.min(t1, TOTAL - 1 / FPS); if (end - t0 > 7 / FPS) holds.push({ name, t: t0, hide: [...hide, ...(hide.includes("base") ? ["cut"] : []), ...moving] }); };
for (const hl of HEADLINES) {
  const exit = Math.min(0.9, Math.max(0.55, hl.end - hl.at - 1.4));
  add(`headline "${hl.lines.join(" / ")}"`, hl.at + 1.15 + 0.1 * hl.lines.length, hl.end - exit - 0.1, ["base", "overlays", "stage", "cursor"]);
}
for (const scene of sceneWindows()) {
  // Pieces that animate by design (a waveform) are skipped; counters and switches declare when they stop (`still`).
  if (scene.loop) continue;
  add(`scene ${scene.key}`, scene.settled, Math.min(scene.leave, SHOT[scene.shot].end) - 0.3, ["base", "heads", "stage", "cursor"]);
}
for (const shot of SHOTS.filter((s) => s.kind === "ui")) {
  // Busy while the camera or cursor moves, a click ripples, or the screen changes; still in between.
  const busy = [
    ...(shot.camera ?? []).filter((k) => k.at > 0 || k.target).map((k) => [k.at, k.at + (k.dur ?? 1.3)]),
    ...(shot.cursor ?? []).map((k) => [k.at, k.at + (k.click ? 0.5 : k.dur ?? 0.9)]),
    ...(shot.images ?? []).filter((i) => i.at > 0).map((i) => [i.at - 0.01, i.at + 0.01]),
  ].sort((a, b) => a[0] - b[0]);
  let from = 0;
  for (const [a, b] of [...busy, [shot.len, shot.len]]) {
    add(`ui ${shot.id} ${from.toFixed(1)}-${a.toFixed(1)}s`, shot.at + from + 0.05, shot.at + a - 0.05, ["overlays", "heads", "stage"]);
    from = Math.max(from, b);
  }
}
for (const shot of SHOTS.filter((s) => s.kind === "end")) add("end card", shot.at + endSettled(), shot.end - 0.1, ["base", "heads", "overlays", "cursor"]);
if (FORMAT === "ugc") {
  // A header, sticker or image holds still once it has arrived. A progress bar moves on purpose, and a hold is
  // measured only while no other overlay is arriving or leaving.
  const overlays = ((await loadStyle())?.plan.overlays ?? []).filter((o) => o.kind !== "progress");
  const span = 6 / FPS;
  for (const [i, o] of overlays.entries()) {
    let t = o.settled + 0.1;
    for (const other of overlays.filter((x) => x !== o).sort((x, y) => x.at - y.at)) {
      if (t + span > other.at - 0.02 && t < other.settled + 0.1) t = other.settled + 0.1;
      if (t + span > other.end - 0.02 && t < other.end + 0.02) t = other.end + 0.05;
    }
    if (t + span < Math.min(o.end, TOTAL) - 1 / FPS) holds.push({ name: `style ${o.kind} ${i} "${(o.text || o.lines?.[0]?.text || "").slice(0, 24)}"`, t, hide: ["base", "cut", "fx", "overlays", "stage", "cursor", "heads", "captions"] });
    else console.log(`not checked: style ${o.kind} ${i} never holds alone for ${span.toFixed(2)}s`);
  }
}

const server = await startServer();
const browser = await chromium.launch(launchOptions());
const pages = [];
for (let i = 0; i < 3; i++) pages.push(await openFramePage(browser, server, 1));
if (FORMAT === "ugc") for (const page of pages) await page.page.addStyleTag({ content: ".sov-progress { visibility: hidden; }" });
const shot = async (page, t, hide) => {
  // The footage and UI images set their own visibility when a frame is drawn, which shows through a hidden parent.
  // Hide them by name with the base, and again after drawing.
  const hidden = hide.includes("base") ? [...hide, "footage", "ui"] : hide;
  await page.only(hidden);
  await page.draw(t);
  await page.only(hidden);
  return createHash("sha1").update(await page.capture("png")).digest("hex").slice(0, 8);
};
let moved = 0;
for (const hold of holds) {
  // Give each page a different history before the hold.
  for (let k = 0; k < pages.length; k++) await shot(pages[k], Math.max(0, hold.t - 0.4 - k * 0.37), hold.hide);
  const hashes = [];
  for (let i = 0; i < 6; i++) hashes.push(await shot(pages[i % 3], hold.t + i / FPS, hold.hide));
  const still = new Set(hashes).size === 1;
  if (!still) moved++;
  console.log(`${still ? "still " : "MOVES "} ${hold.name} at ${hold.t.toFixed(2)}s ${still ? "" : hashes.join(" ")}`);
}
await browser.close();
server.close();
console.log(`${holds.length} holds checked, ${moved} moving`);
if (moved) process.exit(1);
