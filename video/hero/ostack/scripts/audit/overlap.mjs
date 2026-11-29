// The layout check. Side layout: at the moment each glass scene has landed, every piece sits inside the 56px margin,
// at least 12px from every other piece, and clear of the headline on screen. Reel layout: on every frame, headlines
// and glass stay inside the side margins and below the Reels top bar, glass stays above the bottom 350px (caption and
// buttons) and at least 8px above the speaker's head line, and no headline crosses glass. A ugc video is a reel with
// running captions, style overlays and punch-ins, so it adds its own rules: captions and overlays stay inside the
// style's safe area (an inset cutaway counts as an overlay), a caption never crosses a headline, glass or an overlay,
// the head line follows the punch-in and handheld drift, and a full-frame cutaway has no head to clear.
// Usage: node scripts/audit/overlap.mjs
import { chromium } from "playwright-core";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { FPS, FRAMES, HEIGHT, LAYOUT, SHOTS, WIDTH, shotAt } from "../../edit/timeline.js";
import { sceneWindows, MARGIN } from "../../page/overlays.js";
import { launchOptions, OUT } from "../lib/config.mjs";
import { openFramePage } from "../lib/browser.mjs";
import { startServer } from "../lib/server.mjs";
import { FORMAT, loadCutaways, loadStyle } from "../lib/style.mjs";
import { cutawayAt } from "../../core/cutaways.js";
import { SAFE } from "../../core/style.js";

const server = await startServer();
const browser = await chromium.launch(launchOptions());
const frame = await openFramePage(browser, server, 1);
const ugc = FORMAT === "ugc";
// Captions and style overlays are measured for ugc only, so every other format is checked exactly as before.
const boxes = async () => (await measure()).filter((b) => ugc || (b.kind !== "caption" && b.kind !== "overlay"));
const measure = () => frame.page.evaluate(() => {
  const visible = (el) => Number(getComputedStyle(el).opacity) > 0.05;
  const box = (kind, el) => { const r = el.getBoundingClientRect(); return { kind, name: (el.textContent ?? "").trim().slice(0, 30), l: r.left, t: r.top, r: r.right, b: r.bottom, rest: el.offsetTop }; };
  // Headlines are measured line by line, as drawn (a line lifting out has left its resting box); `rest` is where its
  // headline sits when still, for the top bar check. Glass is measured by its visible surface.
  return [
    ...[...document.querySelectorAll("#overlays .piece")].filter((el) => !el.firstElementChild || visible(el.firstElementChild))
      .map((el) => box("piece", el.firstElementChild ?? el)).map((b, i) => ({ ...b, rest: document.querySelectorAll("#overlays .piece")[i]?.offsetTop ?? b.rest })),
    ...[...document.querySelectorAll("#heads .headline .line")].filter(visible).map((el) => ({ ...box("headline", el), rest: el.parentElement.offsetTop })),
    // Captions and style overlays, by the box their text or image fills. A progress bar belongs on an edge.
    ...[...document.querySelectorAll("#captions .cap-line, #captions .ugc-caption")].map((el) => box("caption", el)),
    ...[...document.querySelectorAll("#styled .sov:not(.sov-progress) > *")].map((el) => box("overlay", el)),
    // An inset cutaway is a card on screen; a full-frame one is the picture itself.
    ...[document.querySelector("#cut")].filter((el) => el && getComputedStyle(el).visibility === "visible" && el.offsetWidth < document.body.offsetWidth).map((el) => ({ ...box("overlay", el), name: "inset cutaway", captionsOver: el.dataset.captionsOver === "1" })),
  ];
});
const gap = (a, b) => Math.max(b.l - a.r, a.l - b.r, b.t - a.b, a.t - b.b);
const problems = [];

if (LAYOUT === "reel") {
  const heads = Object.fromEntries(SHOTS.filter((s) => s.kind === "clip").map((s) => {
    const file = join(OUT, "head", `${s.id}.json`);
    return [s.id, existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : null];
  }));
  for (const [id, line] of Object.entries(heads)) if (!line) problems.push(`${id}: no head line measured. Run node scripts/prepare.mjs first.`);
  const loaded = ugc ? await loadStyle() : null, cutaways = ugc ? await loadCutaways() : [];
  const safe = loaded?.safe ?? SAFE, originY = (loaded?.style.camera?.punchIn?.origin.y ?? 0.4) * HEIGHT;
  for (let f = 0; f < FRAMES; f++) {
    const t = f / FPS, shot = shotAt(t);
    await frame.draw(t);
    const all = await boxes(), pieces = all.filter((b) => b.kind === "piece"), lines = all.filter((b) => b.kind === "headline");
    const measured = heads[shot.id]?.[Math.min(heads[shot.id].length - 1, Math.round((t - shot.at) * FPS))];
    // A punch-in scales the footage about its origin, and the head rises with it.
    // A full-frame cutaway hides the speaker, so there is no head to stay clear of.
    const covered = cutawayAt(cutaways, t)?.mode === "full";
    const shake = loaded?.style.camera?.shake, overscan = shake ? 1 + 4 * shake.amplitude * loaded.k / Math.min(WIDTH, HEIGHT) : 1;
    const head = covered ? null : measured != null && loaded ? originY + (measured - originY) * loaded.plan.cameraAt(t) * overscan + loaded.plan.shakeAt(t).y * loaded.k : measured;
    for (const h of lines) if (h.rest < 200) problems.push(`${f}: headline "${h.name}" rests under the Reels top bar`);
    for (const p of pieces) {
      if (p.l < MARGIN - 1 || p.r > WIDTH - MARGIN + 1) problems.push(`${f}: "${p.name}" leaves the side margins`);
      if (p.rest < 200 || p.b > HEIGHT - 350) problems.push(`${f}: "${p.name}" is under the Reels top bar or buttons`);
      if (head != null && p.b > head - 8) problems.push(`${f}: "${p.name}" ends at ${Math.round(p.b)}px, over the head at ${Math.round(head)}px`);
      for (const h of lines) if (gap(h, p) < 0) problems.push(`${f}: headline "${h.name}" crosses "${p.name}"`);
    }
    if (!ugc) continue;
    const captions = all.filter((b) => b.kind === "caption"), overlays = all.filter((b) => b.kind === "overlay");
    for (const b of [...captions, ...overlays]) {
      if (b.l < safe.left - 1 || b.r > WIDTH - safe.right + 1 || b.t < safe.top - 1 || b.b > HEIGHT - safe.bottom + 1) problems.push(`${f}: ${b.kind} "${b.name}" leaves the safe area`);
    }
    for (const c of captions) for (const other of [...lines, ...pieces, ...overlays]) if (!other.captionsOver && gap(c, other) < 0) problems.push(`${f}: caption "${c.name}" crosses ${other.kind} "${other.name}"`);
  }
  console.log(`${FRAMES} frames checked, ${problems.length} layout problems`);
} else {
  const scenes = sceneWindows();
  for (const scene of scenes) {
    await frame.draw(Math.min(scene.settled, scene.leave - 0.05));
    const all = await boxes();
    for (let i = 0; i < all.length; i++) {
      const a = all[i];
      if (a.kind === "piece" && (a.l < MARGIN - 1 || a.t < MARGIN - 1 || a.r > WIDTH - MARGIN + 1 || a.b > HEIGHT - MARGIN + 1)) problems.push(`scene ${scene.key}: "${a.name}" leaves the ${MARGIN}px margin`);
      for (let j = i + 1; j < all.length; j++) {
        const b = all[j];
        if (a.kind === "headline" && b.kind === "headline") continue;
        const d = gap(a, b);
        if (d < 12) problems.push(`scene ${scene.key}: "${a.name}" and "${b.name}" ${d < 0 ? "overlap" : `are ${Math.round(d)}px apart`}`);
      }
    }
  }
  console.log(`${scenes.length} scenes checked, ${problems.length} layout problems`);
}
problems.slice(0, 20).forEach((p) => console.log(`  ${p}`));
if (problems.length > 20) console.log(`  and ${problems.length - 20} more: fix these and run again to see the rest.`);
await browser.close();
server.close();
if (problems.length) process.exit(1);
