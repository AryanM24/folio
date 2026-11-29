// Draws one complete frame for any second of the timeline: the picture (footage or product UI), glass overlays,
// the corner mark, the end card and headlines. The footage is drawn inside the page so glass can blur real pixels.
// Scripts call window.renderFrame(t), then window.settle(), then wait two animation frames before capturing.
import { BRAND } from "../edit/brand.js";
import { SHOTS, SHOT, TOTAL, FPS, WIDTH, HEIGHT, LAYOUT, CUTS, shotAt, place, kept } from "../edit/timeline.js";
import { CAPTIONS } from "../edit/captions.js";
import { parseStyle, SAFE } from "../core/style.js";
import { stylePlan } from "../core/effects.js";
import { cutawayPlan } from "../core/cutaways.js";
import { renderCutaway } from "./cutaway.js";
import { compileCaptions, renderCaptions, scriptWords } from "./captions.js";
import { renderStyledCaptions, renderStyleOverlays } from "./style-layer.js";
import { renderHeadlines } from "./headlines.js";
import { renderOverlays, MARGIN } from "./overlays.js";
import { renderUi } from "./ui-shot.js";
import { renderEnd } from "./end-card.js";
import { renderScene } from "./folio.js";

const $ = (id) => document.getElementById(id);
const layers = { base: $("base"), footage: $("footage"), ui: $("ui"), cut: $("cut"), fx: $("fx"), overlays: $("overlays"), stage: $("stage"), cursor: $("cursor"), heads: $("heads"), styled: $("styled"), captions: $("captions") };
window.layers = layers;

// A file the edit names must load, and a failure must say which file and where it is named.
// The face is registered at the weight it was drawn for, so the browser never fakes a bold on top of it.
async function font(family, file, owner, weight = null) {
  try { document.fonts.add(await new FontFace(family, `url(/${file})`, weight ? { weight: String(weight) } : {}).load()); }
  catch { throw new Error(`Font file "${file}" (${family}${weight ? ` ${weight}` : ""}) could not be loaded. Run node scripts/fonts.mjs --style, put it at that path, or set the font file to null in ${owner}.`); }
}
async function image(file, owner) {
  const probe = new Image();
  probe.src = `/${file}`;
  try { await probe.decode(); }
  catch { throw new Error(`Image "${file}" could not be loaded. Put it at that path, or remove it from ${owner}.`); }
  return probe.naturalWidth / probe.naturalHeight;
}
// edit/style.json and edit/cutaways.json are optional: without them the page draws exactly what it drew before.
async function optional(name, read) {
  const response = await fetch(`/edit/${name}`);
  if (response.status === 404) return null;
  if (!response.ok) throw new Error(`edit/${name} could not be read (HTTP ${response.status}).`);
  let data;
  try { data = JSON.parse(await response.text()); }
  catch (error) { throw new Error(`edit/${name} is not usable: ${error.message}`); }
  return read(data);
}

const style = await optional("style.json", (data) => { try { return parseStyle(data).style; } catch (error) { throw new Error(`edit/style.json is not usable: ${error.message}`); } });
const timeline = { SHOT, SHOTS, TOTAL, CUTS, place, kept, shotAt };
const captionStyle = style?.captions ?? null;
const captionPhrases = compileCaptions(CAPTIONS, timeline, captionStyle ? { maxWords: captionStyle.maxWords, maxChars: captionStyle.maxChars } : {});
const words = scriptWords(CAPTIONS, timeline);
const plan = style ? stylePlan(style, timeline, words) : null;
const cutaways = await optional("cutaways.json", (data) => cutawayPlan(data, timeline, words, style?.broll.mode)) ?? [];
// Style sizes are pixels on the style's own canvas; this canvas may be another size.
const k = style?.canvas ? WIDTH / style.canvas.width : 1;
const safe = Object.fromEntries(Object.entries(style?.canvas?.safe ?? SAFE).map(([side, px]) => [side, px * k]));
// Handheld drift moves the footage a few pixels, so it is scaled up enough that no edge ever shows.
const overscan = style?.camera?.shake ? 1 + 4 * style.camera.shake.amplitude * k / Math.min(WIDTH, HEIGHT) : 1;
const env = { k, safe, width: WIDTH, height: HEIGHT, family: captionStyle?.font.family ?? null };
Object.assign(document.body.style, { width: `${WIDTH}px`, height: `${HEIGHT}px`, background: BRAND.background });
document.body.classList.add(`layout-${LAYOUT}`);
document.documentElement.style.setProperty("--font", BRAND.font ? `"${BRAND.font.family}"` : "system-ui");
if (BRAND.font?.file) await font(BRAND.font.family, BRAND.font.file, "edit/brand.js");
if (BRAND.mark) await image(BRAND.mark, "edit/brand.js (mark)");
// Every font the style names is loaded before the first frame is drawn.
if (captionStyle?.font.family && captionStyle.font.file) await font(captionStyle.font.family, captionStyle.font.file, "edit/style.json (captions.font.file)", captionStyle.font.weight);
for (const [i, overlay] of (style?.overlays ?? []).entries()) {
  if (overlay.font?.family && overlay.font.file) await font(overlay.font.family, overlay.font.file, `edit/style.json (overlays[${i}].font.file)`, overlay.font.weight);
}
for (const overlay of plan?.overlays ?? []) if (overlay.file) await image(overlay.file, "edit/style.json (overlays)");
if (style?.grade) layers.footage.style.filter = `brightness(${style.grade.brightness}) contrast(${style.grade.contrast}) saturate(${style.grade.saturation})`;
// Every zoom (punch-in, push, a shot's own zoom) holds this point still: about face height unless the style moves it.
const origin = style?.camera?.punchIn?.origin ?? { x: 0.5, y: 0.4 };
if (style) layers.footage.style.transformOrigin = `${origin.x * 100}% ${origin.y * 100}%`;
// ?scale=0.5|1|2 picks the footage frames prepared at that scale.
const FOOTAGE = `/output/footage/${new URLSearchParams(location.search).get("scale") ?? "1"}`;
// Width over height of each cutaway, for insets: a still's own shape, a clip's from the frames prepare extracted.
const shapes = {};
const clips = cutaways.some((c) => c.video) ? await (await fetch("/output/cutaways.json")).json().catch(() => { throw new Error("Cutaway clips are not prepared. Run node scripts/prepare.mjs."); }) : {};
for (const c of cutaways) shapes[c.index] = c.video ? clips[c.index]?.aspect ?? 16 / 9 : await image(c.file, `edit/cutaways.json (cutaway ${c.index})`);
const manifest = SHOTS.some((shot) => shot.kind === "ui") ? await (await fetch("/output/ui/manifest.json")).json() : null;
const corner = document.createElement("div");
corner.className = "corner-mark";
if (BRAND.mark) corner.innerHTML = `<img class="mark" src="/${BRAND.mark}" alt="">`;
document.body.appendChild(corner);

// Flash and fade on cuts, and the vignette, sit over the picture and under glass and text.
function renderFx(t) {
  layers.fx.replaceChildren();
  const { flash, fade } = plan.fxAt(t);
  const add = (background, opacity) => {
    const el = document.createElement("div");
    Object.assign(el.style, { background, opacity: opacity.toFixed(4) });
    layers.fx.appendChild(el);
  };
  if (style.grade?.vignette) add(`radial-gradient(ellipse at center, transparent 55%, rgba(0, 0, 0, ${style.grade.vignette}) 100%)`, 1);
  if (flash > 0) add("#fff", flash);
  if (fade > 0) add("#000", fade);
}
let footageSrc = "";

const hasFootage = (shot) => shot.kind === "clip" || (shot.kind === "end" && Boolean(shot.file));

window.renderFrame = async (t) => {
  const shot = shotAt(t), local = t - shot.at;
  const src = hasFootage(shot)
    ? `${FOOTAGE}/${shot.id}/f${String(Math.min(Math.round(shot.len * FPS) - 1, Math.max(0, Math.round(local * FPS)))).padStart(6, "0")}.jpg`
    : "";
  if (src !== footageSrc) {
    footageSrc = src;
    layers.footage.style.visibility = src ? "visible" : "hidden";
    if (src) { layers.footage.src = src; await layers.footage.decode().catch(() => {}); }
  }
  document.body.classList.toggle("on-ui", shot.kind === "ui");
  if (shot.kind === "ui") await renderUi(layers.ui, layers.cursor, manifest, shot, local, WIDTH, HEIGHT);
  // Folio scenes: real app windows on a Mac desktop (page/folio.js); labels and keycaps go in the cursor layer.
  else if (shot.kind === "scene") await renderScene(layers.ui, layers.cursor, shot, local);
  else { layers.ui.replaceChildren(); layers.cursor.replaceChildren(); }
  renderOverlays(layers.overlays, shot, t, WIDTH);
  if (shot.kind === "end") renderEnd(layers.stage, local, !hasFootage(shot));
  else layers.stage.replaceChildren();
  renderHeadlines(layers.heads, t);
  if (captionStyle) renderStyledCaptions(layers.captions, captionPhrases, t, captionStyle, env);
  else renderCaptions(layers.captions, captionPhrases, t, WIDTH, HEIGHT);
  if (cutaways.length) await renderCutaway(layers.cut, $("cutimg"), cutaways, t, { width: WIDTH, height: HEIGHT, fps: FPS, footage: FOOTAGE, shapes });
  if (plan) {
    // Punch-ins, pushes and handheld drift move the footage only, never the layers above it.
    const drift = plan.shakeAt(t);
    const move = overscan === 1 ? "" : `translate3d(${(drift.x * k).toFixed(3)}px, ${(drift.y * k).toFixed(3)}px, 0) `;
    layers.footage.style.transform = `${move}scale(${(plan.cameraAt(t) * overscan).toFixed(5)})`;
    renderFx(t);
    renderStyleOverlays(layers.styled, plan.overlays, t, TOTAL, env);
  }
  // The mark stays still and whole in the free top corner, and moves only on a cut.
  // Reels carry no corner mark: the mark appears in the call-to-action capsule instead.
  const side = shot.kind !== "end" && LAYOUT !== "reel" && BRAND.mark ? shot.corner : null;
  corner.style.display = side ? "block" : "none";
  corner.style.left = side === "left" ? `${MARGIN}px` : "auto";
  corner.style.right = side === "right" ? `${MARGIN}px` : "auto";
};

// Resolves once fonts and every image have decoded, so no frame catches a half-loaded image.
window.settle = async () => {
  await document.fonts.ready;
  await Promise.all([...document.images].map((img) => (img.complete ? img.decode().catch(() => {}) : new Promise((r) => { img.onload = img.onerror = r; }))));
};
