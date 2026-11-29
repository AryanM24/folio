// Cutaways (B-roll): a still image or a video clip that covers the speaker for a stretch while the speaker's audio
// keeps playing. They live in edit/cutaways.json because they are this video's own content, not a reusable look.
// Unlike a style field, a cutaway that cannot be placed stops the render with its index and the reason.
import { clamp } from "./motion.js";
import { resolveAnchor } from "./effects.js";

const STILL = /\.(png|jpe?g|webp)$/i, VIDEO = /\.(mp4|mov|m4v|webm)$/i;
const isObject = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
const anchorOk = (v) => v === "start" || v === "end" || (typeof v === "number" && Number.isFinite(v) && v >= 0) || (isObject(v) && Number.isInteger(v.word) && v.word >= 0) || (isObject(v) && typeof v.shot === "string");
const between = (v, min, max, fallback) => (v === undefined || v === null ? fallback : typeof v === "number" && v >= min && v <= max ? v : NaN);

/**
 * `raw` is { version: 1, cutaways: [{ file, from, to, mode?, push?, start?, position?, width?, radius?, alpha? }] }.
 * `captionsOver: true` lets captions lie over this inset, as many references have them over a presenter's chest.
 * `alpha: true` keeps a clip's transparency (a cut-out presenter from scripts/cutout.mjs), drawn with no card behind it.
 * Returns each cutaway with its output window (`at`, `end`), in order. `defaultMode` is the style's broll.mode.
 */
export function cutawayPlan(raw, { TOTAL, SHOT }, words, defaultMode = "full") {
  if (raw == null) return [];
  if (!isObject(raw) || !Array.isArray(raw.cutaways)) throw new Error('edit/cutaways.json must be { "version": 1, "cutaways": [...] }');
  const plan = raw.cutaways.map((c, i) => {
    const bad = (why) => new Error(`edit/cutaways.json cutaway ${i}${c?.file ? ` (${c.file})` : ""}: ${why}`);
    if (!isObject(c) || typeof c.file !== "string") throw bad("needs a file");
    const video = VIDEO.test(c.file);
    if (!video && !STILL.test(c.file)) throw bad("the file must be a png, jpg or webp still, or an mp4, mov, m4v or webm clip");
    if (c.file.startsWith("/") || c.file.includes("..")) throw bad("the file must be a path inside the video folder");
    if (!anchorOk(c.from) || !anchorOk(c.to)) throw bad('from and to must each be "start", "end", seconds, {"word": n} or {"shot": "<id>"}');
    const at = resolveAnchor(c.from, words, TOTAL, SHOT, "start"), end = resolveAnchor(c.to, words, TOTAL, SHOT, "end");
    if (at === null || end === null) throw bad(`a word anchor is past the last word (${words.length - 1}), or a shot anchor names a shot that is not in the plan`);
    if (!(end > at)) throw bad(`it ends at ${end.toFixed(2)}s, not after it starts at ${at.toFixed(2)}s`);
    const mode = c.mode ?? defaultMode;
    if (mode !== "full" && mode !== "inset") throw bad('mode is "full" or "inset"');
    const out = {
      index: i, file: c.file, video, at, end, mode, alpha: c.alpha === true, captionsOver: c.captionsOver === true,
      // A slow push: the picture grows from 1 to this scale across the cutaway. Stills default to a slight one.
      push: between(c.push, 1, 1.5, video ? 1 : 1.06), start: between(c.start, 0, 36000, 0),
      x: between(c.position?.x, 0, 1, 0.5), y: between(c.position?.y, 0, 1, 0.3), width: between(c.width, 0.2, 1, 0.7), radius: between(c.radius, 0, 400, 28),
    };
    for (const [key, value] of Object.entries(out)) if (Number.isNaN(value)) throw bad(`${key === "x" || key === "y" ? `position.${key}` : key} is out of range`);
    return out;
  }).sort((a, b) => a.at - b.at);
  for (let i = 1; i < plan.length; i++) {
    if (plan[i].at < plan[i - 1].end - 1e-9) throw new Error(`edit/cutaways.json cutaways ${plan[i - 1].index} and ${plan[i].index} overlap (${plan[i].at.toFixed(2)}s is before ${plan[i - 1].end.toFixed(2)}s)`);
  }
  return plan;
}

export const cutawayAt = (plan, t) => plan.find((c) => t >= c.at - 1e-9 && t < c.end - 1e-9) ?? null;
/** How far through a cutaway `t` is, 0 to 1, and the scale its push has reached. */
export const cutawayPush = (c, t) => 1 + (c.push - 1) * clamp((t - c.at) / (c.end - c.at));
/** Output frames a video cutaway needs at this frame rate. */
export const cutawayFrames = (c, fps) => Math.max(1, Math.round((c.end - c.at) * fps));
