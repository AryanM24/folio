// The Folio hero: real Folio windows (media/ui/, drawn by the app itself) on a Mac desktop, a camera that punches in on
// the action, and a beat. Each "scene" shot is drawn by page/folio.js on its own clock (seconds from the shot start).
// Sound cues live in edit/sfx.js on the same clocks, so picture and sound cannot drift.
import { build } from "../core/timeline.js";
import { BRAND } from "./brand.js";

export const { WIDTH, HEIGHT, FPS, FRAMES, TOTAL, LAYOUT, SHOTS, SHOT, HEADLINES, NARRATION, MUSIC, CUTS, place, kept, shotAt } = build({
  canvas: BRAND.canvas,
  fps: 30,
  shots: [
    { id: "intro", kind: "scene", len: 2.5 },
    { id: "shelf", kind: "scene", len: 6.5 },
    { id: "palette", kind: "scene", len: 3.5 },
    { id: "combine", kind: "scene", len: 4.5 },
    { id: "video", kind: "scene", len: 6.5 },
    { id: "agent", kind: "scene", len: 5.5 },
    { id: "end", kind: "scene", len: 3.5 },
  ],
  headlines: [],
  narration: [],
  // A beat synthesised by scripts/sound-design.mjs (120 BPM, so every cut lands on a beat).
  music: { file: "music.wav", at: 0 },
});
