// The video's format and its style file, for the scripts. The page reads the same file through core/style.js, so the
// audits measure what the renderer drew. Both work on folders made before styles existed.
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import * as timeline from "../../edit/timeline.js";
import { parseStyle, SAFE } from "../../core/style.js";
import { stylePlan } from "../../core/effects.js";
import { cutawayPlan } from "../../core/cutaways.js";
import { compileCaptions, scriptWords } from "../../page/captions.js";
import { fail, ROOT } from "./config.mjs";

// A timeline written by `ugc shots` names its format. Older folders are told apart by what they hold.
export const FORMAT = timeline.FORMAT ?? (existsSync(join(ROOT, "ugc", "project.json")) ? "ugc"
  : timeline.LAYOUT === "reel" ? "reel" : timeline.SHOTS.some((shot) => shot.kind === "ui") ? "product-demo" : "irl");

const captions = async () => {
  const file = join(ROOT, "edit", "captions.js");
  return existsSync(file) ? (await import("../../edit/captions.js")).CAPTIONS : [];
};

/** Where each cutaway in edit/cutaways.json falls; [] without the file. A cutaway that cannot be placed stops here. */
export async function loadCutaways() {
  const file = join(ROOT, "edit", "cutaways.json");
  if (!existsSync(file)) return [];
  try {
    const style = existsSync(join(ROOT, "edit", "style.json")) ? parseStyle(JSON.parse(readFileSync(join(ROOT, "edit", "style.json"), "utf8"))).style : null;
    return cutawayPlan(JSON.parse(readFileSync(file, "utf8")), timeline, scriptWords(await captions(), timeline), style?.broll.mode);
  } catch (error) { fail(error.message.startsWith("edit/") ? error.message : `edit/cutaways.json is not usable: ${error.message}`); }
}

/** null without edit/style.json; otherwise the parsed style, where its timed parts fall, and what will not be drawn. */
export async function loadStyle() {
  const file = join(ROOT, "edit", "style.json");
  if (!existsSync(file)) return null;
  let parsed;
  try { parsed = parseStyle(JSON.parse(readFileSync(file, "utf8"))); }
  catch (error) { fail(`edit/style.json is not usable: ${error.message}`); }
  const plan = stylePlan(parsed.style, timeline, scriptWords(await captions(), timeline));
  const k = parsed.style.canvas ? timeline.WIDTH / parsed.style.canvas.width : 1;
  const safe = Object.fromEntries(Object.entries(parsed.style.canvas?.safe ?? SAFE).map(([side, px]) => [side, px * k]));
  return { style: parsed.style, plan, k, safe, unsupported: [...parsed.unsupported, ...plan.notes] };
}

/** Files the edit names that are not on disk, each with where it is named. */
export async function missingAssets(loaded, cutaways = []) {
  const { BRAND } = await import("../../edit/brand.js");
  const named = [
    [BRAND.font?.file, "edit/brand.js (font.file)"], [BRAND.mark, "edit/brand.js (mark)"],
    [loaded?.style.captions?.font.file, "edit/style.json (captions.font.file)", loaded?.style.captions?.font],
    ...(loaded?.style.overlays ?? []).map((overlay, i) => [overlay.font?.file, `edit/style.json (overlays[${i}].font.file)`, overlay.font]),
    ...(loaded?.style.overlays ?? []).map((overlay, i) => [overlay.file, `edit/style.json (overlays[${i}].file)`]),
    ...cutaways.map((c) => [c.file, `edit/cutaways.json (cutaway ${c.index})`]),
  ];
  return named.filter(([file]) => file && !existsSync(join(ROOT, file))).map(([file, owner, font]) => (font
    ? `Font ${font.family} ${font.weight} is missing: ${file} is not on disk. Run: node scripts/fonts.mjs "${font.family}" --weights ${font.weight}   (or set the file to null in ${owner})`
    : `${file} is missing. Put the file there, or ${owner.includes("cutaway") ? "remove it from" : "set it to null in"} ${owner}.`));
}

/** Prints what the style changes and what it cannot; stops on a missing file before a browser starts. */
export async function reportStyle() {
  // Captions first: hand-written phrases that do not cover the words stop here, before a browser starts.
  try { compileCaptions(await captions(), timeline); } catch (error) { fail(error.message); }
  const loaded = await loadStyle(), cutaways = await loadCutaways();
  const missing = await missingAssets(loaded, cutaways);
  if (missing.length) fail(missing.join("\n"));
  for (const c of cutaways) console.log(`cutaway ${c.index}: ${c.file}, ${c.at.toFixed(2)}-${c.end.toFixed(2)}s, ${c.mode}${c.push > 1 ? `, push to ${c.push}` : ""}`);
  if (!loaded) { console.log("style: none (edit/style.json not found), house look"); return null; }
  const { style, plan, unsupported } = loaded;
  const parts = [
    style.captions && (style.captions.enabled ? `captions ${style.captions.size}px ${style.captions.case}, active word ${style.captions.active.mode}` : "captions off"),
    plan.overlays.length && `${plan.overlays.length} overlay(s)`, plan.toggles.length && `${plan.toggles.length} punch-in toggle(s)`,
    style.camera?.push && "push", style.camera?.shake && `handheld drift ${style.camera.shake.amplitude}px`, plan.events.length && `${plan.events.length} transition(s)`, style.grade && "grade",
  ].filter(Boolean);
  console.log(`style: ${style.name ?? "unnamed"}: ${parts.join(", ") || "nothing to draw"}`);
  if (unsupported.length) console.log(`style fields not applied (${unsupported.length}):\n${unsupported.map((field) => `  ${field}`).join("\n")}`);
  return loaded;
}
