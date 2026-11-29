// One plain sound, synthesised, and cued from the animation timings so it can never drift from the picture: a soft
// whoosh on the opening headline (a reel's hook) and as each glass scene enters. Pops, ticks, typing, chimes and a
// swell can be added from the same cues (references/audio.md); keep each short and well under the voice.
// edit/style.json can ask for the same whoosh on every cut (`sound.sfx` with `on: "cut"`).
// Writes output/sfx/whoosh.wav and output/sfx/cues.json. Usage: node scripts/sound-effects.mjs
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { CUTS, HEADLINES } from "../edit/timeline.js";
import { sceneWindows } from "../page/overlays.js";
import { OUT } from "./lib/config.mjs";
import { ffmpegSync } from "./lib/ffmpeg.mjs";
import { loadStyle } from "./lib/style.mjs";

const dir = join(OUT, "sfx");
mkdirSync(dir, { recursive: true });
// Soft air: band-limited pink noise with a smooth swell and release, kept well under the voice.
ffmpegSync(["-f", "lavfi", "-i", "anoisesrc=color=pink:duration=0.95:amplitude=0.7:seed=7",
  "-af", "highpass=f=320,lowpass=f=2600,afade=t=in:d=0.45:curve=qsin,afade=t=out:st=0.45:d=0.5:curve=qsin,volume=0.32",
  "-ac", "2", "-ar", "48000", join(dir, "whoosh.wav")]);
const cues = [];
const push = (t) => { if (t >= 0 && !cues.some((c) => Math.abs(c - t) < 0.3)) cues.push(+t.toFixed(3)); };
if (HEADLINES[0]) push(Math.max(0, HEADLINES[0].at - 0.08));
for (const scene of sceneWindows()) push(scene.enter - 0.08);
if ((await loadStyle())?.style.sound?.sfx.length) for (const cut of CUTS) push(cut - 0.3);
cues.sort((a, b) => a - b);
writeFileSync(join(dir, "cues.json"), JSON.stringify(cues));
console.log(`${cues.length} whooshes: ${cues.map((t) => t.toFixed(2)).join(", ")}`);
