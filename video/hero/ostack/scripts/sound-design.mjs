// The Folio hero's whole soundtrack, synthesised here from oscillators and seeded noise: no samples, no downloads,
// nothing anyone else owns (see CREDITS.md). Writes media/music.wav (a 120 BPM bed whose bars land on the cuts),
// output/sfx/<sound>.wav and output/sfx/cues.json ([{ t, file, gain }]) from edit/sfx.js, on the same timeline as
// the picture. Usage: node scripts/sound-design.mjs
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { TOTAL, SHOTS, place } from "../edit/timeline.js";
import { SFX } from "../edit/sfx.js";
import { MEDIA, OUT } from "./lib/config.mjs";

const SR = 48000;
const TAU = Math.PI * 2;

// ---------- primitives ----------
let seed = 12345;
const noise = () => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return seed / 0x3fffffff - 1; };
const buf = (sec) => new Float32Array(Math.ceil(sec * SR));
const midi = (n) => 440 * 2 ** ((n - 69) / 12);

// RBJ biquad, with a cutoff that can change per sample.
function biquad(type) {
  let x1 = 0, x2 = 0, y1 = 0, y2 = 0;
  return (x, f, q = 0.707) => {
    const w = TAU * Math.min(f, SR * 0.45) / SR, c = Math.cos(w), s = Math.sin(w), a = s / (2 * q);
    let b0, b1, b2;
    if (type === "lp") { b0 = (1 - c) / 2; b1 = 1 - c; b2 = b0; }
    else if (type === "hp") { b0 = (1 + c) / 2; b1 = -(1 + c); b2 = b0; }
    else { b0 = a; b1 = 0; b2 = -a; }
    const a0 = 1 + a, a1 = -2 * c, a2 = 1 - a;
    const y = (b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2) / a0;
    x2 = x1; x1 = x; y2 = y1; y1 = y;
    return y;
  };
}
const saw = (ph) => 2 * (ph - Math.floor(ph + 0.5));

// ---------- sounds ----------
function kick(gain = 1) {
  const b = buf(0.5); let ph = 0;
  for (let i = 0; i < b.length; i++) {
    const t = i / SR, f = 48 + 140 * Math.exp(-t * 32);
    ph += f / SR;
    b[i] = gain * (Math.sin(TAU * ph) * Math.exp(-t * 6.5) + 0.35 * noise() * Math.exp(-t * 300));
    b[i] = Math.tanh(b[i] * 1.6);
  }
  return b;
}
function clap(gain = 1) {
  const b = buf(0.35), bp = biquad("bp");
  for (let i = 0; i < b.length; i++) {
    const t = i / SR;
    const env = [0, 0.011, 0.022].reduce((e, d) => e + (t >= d ? Math.exp(-(t - d) * (d === 0.022 ? 16 : 120)) : 0), 0);
    b[i] = gain * 1.6 * bp(noise(), 1300, 0.9) * env;
  }
  return b;
}
function hat(len = 0.05, gain = 1) {
  const b = buf(len + 0.02), hp = biquad("hp");
  for (let i = 0; i < b.length; i++) { const t = i / SR; b[i] = gain * hp(noise(), 7500) * Math.exp(-t / (len / 4)); }
  return b;
}
function bassNote(n, len) {
  const b = buf(len + 0.05), lp = biquad("lp"); let ph = 0, ph2 = 0;
  for (let i = 0; i < b.length; i++) {
    const t = i / SR, f = midi(n);
    ph += f / SR; ph2 += f / 2 / SR;
    const env = Math.min(1, t / 0.005) * Math.exp(-t * 3) * (t < len ? 1 : Math.exp(-(t - len) * 60));
    b[i] = (0.55 * lp(saw(ph), 300 + 1600 * Math.exp(-t * 18), 1.1) + 0.6 * Math.sin(TAU * ph2 * 2)) * env;
  }
  return b;
}
function pluck(notes, len = 0.32, gain = 1) {
  const b = buf(len + 0.3), lp = biquad("lp");
  const phs = notes.map(() => 0);
  for (let i = 0; i < b.length; i++) {
    const t = i / SR;
    let s = 0;
    notes.forEach((n, j) => { phs[j] += midi(n) * (1 + 0.002 * j) / SR; s += saw(phs[j]); });
    b[i] = gain * 0.22 * lp(s, 600 + 4200 * Math.exp(-t * 14), 1.4) * Math.min(1, t / 0.003) * Math.exp(-t * 7);
  }
  return b;
}
function pad(notes, len, gain = 1) {
  const b = buf(len), lp = biquad("lp");
  const phs = notes.flatMap(() => [0, 0]);
  for (let i = 0; i < b.length; i++) {
    const t = i / SR;
    let s = 0;
    notes.forEach((n, j) => { for (const d of [0, 1]) { phs[2 * j + d] += midi(n) * (d ? 1.004 : 0.997) / SR; s += saw(phs[2 * j + d]); } });
    const env = Math.min(1, t / 0.6) * Math.min(1, (len - t) / 1.2);
    b[i] = gain * 0.06 * lp(s, 900 + 300 * Math.sin(t * 0.8), 0.8) * env;
  }
  return b;
}
// Air moving past: noise through a band-pass that sweeps, shaped by a bell.
function whoosh(len, f0, f1, f2, gain = 1) {
  const b = buf(len), bp = biquad("bp"), bp2 = biquad("bp");
  for (let i = 0; i < b.length; i++) {
    const k = i / b.length;
    const f = k < 0.55 ? f0 * (f1 / f0) ** (k / 0.55) : f1 * (f2 / f1) ** ((k - 0.55) / 0.45);
    const env = Math.sin(Math.PI * Math.min(1, k ** 0.8)) ** 2;
    const n = noise();
    b[i] = gain * 2.2 * (bp(n, f, 1.2) + 0.5 * bp2(n, f * 2.1, 2)) * env;
  }
  return b;
}
function click() {
  const b = buf(0.04), bp = biquad("bp");
  for (let i = 0; i < b.length; i++) { const t = i / SR; b[i] = 1.4 * bp(noise(), 3800, 1.5) * Math.exp(-t * 500) + 0.35 * Math.sin(TAU * 1900 * t) * Math.exp(-t * 260); }
  return b;
}
function key() {
  const b = buf(0.07), bp = biquad("bp");
  for (let i = 0; i < b.length; i++) { const t = i / SR; b[i] = 1.1 * bp(noise(), 2600, 1.2) * Math.exp(-t * 320) + 0.5 * Math.sin(TAU * 210 * t) * Math.exp(-t * 90); }
  return b;
}
function pop() {
  const b = buf(0.14); let ph = 0;
  for (let i = 0; i < b.length; i++) { const t = i / SR, f = 260 + 900 * Math.exp(-t * 45); ph += f / SR; b[i] = 0.9 * Math.sin(TAU * ph) * Math.min(1, t / 0.002) * Math.exp(-t * 30); }
  return b;
}
function drop() {
  const b = buf(0.35), lp = biquad("lp"); let ph = 0;
  for (let i = 0; i < b.length; i++) { const t = i / SR, f = 55 + 120 * Math.exp(-t * 25); ph += f / SR; b[i] = 0.95 * Math.sin(TAU * ph) * Math.exp(-t * 11) + 0.4 * lp(noise(), 900) * Math.exp(-t * 40); }
  return b;
}
function tick() {
  const b = buf(0.03);
  for (let i = 0; i < b.length; i++) { const t = i / SR; b[i] = 0.5 * Math.sin(TAU * 4200 * t) * Math.exp(-t * 200); }
  return b;
}
// Success: a bright two-note bell (a fifth, then the octave).
function ding() {
  const b = buf(1.6);
  const bell = (f, t) => [1, 2.01, 3.03].reduce((s, m, j) => s + Math.sin(TAU * f * m * t) * [1, 0.35, 0.12][j] * Math.exp(-t * (3 + j * 4)), 0);
  for (let i = 0; i < b.length; i++) {
    const t = i / SR;
    b[i] = 0.32 * (bell(midi(84), t) * Math.min(1, t / 0.002) + (t > 0.09 ? bell(midi(91), t - 0.09) : 0));
  }
  return b;
}
function snip() {
  const b = buf(0.18), bp = biquad("bp");
  for (let i = 0; i < b.length; i++) {
    const t = i / SR;
    const e = Math.exp(-t * 260) + (t > 0.045 ? 0.8 * Math.exp(-(t - 0.045) * 240) : 0);
    b[i] = 1.3 * bp(noise(), 5200, 2.5) * e + 0.25 * Math.sin(TAU * 3300 * t) * Math.exp(-t * 30);
  }
  return b;
}
function riser() {
  const len = 0.6, b = buf(len), bp = biquad("bp"); let ph = 0;
  for (let i = 0; i < b.length; i++) {
    const k = i / b.length, f = 300 * 12 ** k; ph += f / SR;
    b[i] = (0.9 * bp(noise(), f * 2, 2) + 0.15 * saw(ph)) * k ** 2;
  }
  return b;
}
function hit() {
  const b = buf(3.2), k = kick(1.2), hp = biquad("hp"), lp = biquad("lp");
  for (let i = 0; i < b.length; i++) {
    const t = i / SR;
    b[i] = (i < k.length ? k[i] : 0) + 0.45 * lp(hp(noise(), 3000), 9000) * Math.exp(-t * 2.2);
  }
  const chord = pluck([53, 60, 64, 67, 69, 76], 1.0, 1.6);
  for (let i = 0; i < chord.length; i++) b[i] += chord[i];
  return b;
}

// ---------- writing ----------
function wav(file, left, right = left) {
  const n = left.length, data = Buffer.alloc(44 + n * 4);
  data.write("RIFF", 0); data.writeUInt32LE(36 + n * 4, 4); data.write("WAVEfmt ", 8);
  data.writeUInt32LE(16, 16); data.writeUInt16LE(1, 20); data.writeUInt16LE(2, 22); data.writeUInt32LE(SR, 24);
  data.writeUInt32LE(SR * 4, 28); data.writeUInt16LE(4, 32); data.writeUInt16LE(16, 34); data.write("data", 36); data.writeUInt32LE(n * 4, 40);
  let peak = 0;
  for (let i = 0; i < n; i++) peak = Math.max(peak, Math.abs(left[i]), Math.abs(right[i]));
  const g = peak > 0.98 ? 0.98 / peak : 1;
  for (let i = 0; i < n; i++) {
    data.writeInt16LE(Math.round(Math.max(-1, Math.min(1, left[i] * g)) * 32767), 44 + i * 4);
    data.writeInt16LE(Math.round(Math.max(-1, Math.min(1, right[i] * g)) * 32767), 46 + i * 4);
  }
  writeFileSync(file, data);
}
// Stereo placement: pan in [-1, 1]; a sweep pans from `pan` to `-pan` over the sound.
function stereo(mono, pan = 0, sweep = false) {
  const l = new Float32Array(mono.length), r = new Float32Array(mono.length);
  for (let i = 0; i < mono.length; i++) {
    const p = sweep ? pan * (1 - 2 * i / mono.length) : pan, a = (p + 1) * Math.PI / 4;
    l[i] = mono[i] * Math.cos(a) * Math.SQRT2; r[i] = mono[i] * Math.sin(a) * Math.SQRT2;
  }
  return [l, r];
}

// ---------- the bed ----------
const BEAT = 0.5;
const L = new Float32Array(Math.ceil((TOTAL + 0.5) * SR)), R = new Float32Array(L.length);
const put = (sound, t, gain = 1, pan = 0) => {
  const at = Math.round(t * SR), [l, r] = stereo(sound, pan);
  for (let i = 0; i < l.length && at + i < L.length; i++) { L[at + i] += l[i] * gain; R[at + i] += r[i] * gain; }
};
const groove0 = SHOTS[1].at, end = SHOTS.at(-1).at;
// Fmaj9, Dm9, Bbmaj9, C6/9: one bar (2 s) each.
const CHORDS = [[53, [57, 60, 64, 67]], [50, [57, 60, 65, 64]], [46, [57, 60, 62, 65]], [48, [55, 60, 62, 64]]];
const K = kick(), C = clap(), HC = hat(0.04), HO = hat(0.22, 0.8);
// Intro: a pad swells and the hats tick in, filtered, until the first cut.
put(pad([53, 57, 60, 64, 67], groove0 + 0.6, 1.1), 0, 1);
for (let t = 0.5; t < groove0; t += BEAT / 2) put(HC, t, 0.25 + 0.3 * (t / groove0), 0.3);
for (let t = groove0; t < end - 1e-6; t += BEAT) {
  const beat = Math.round((t - groove0) / BEAT), bar = Math.floor(beat / 4), inBar = beat % 4;
  const [root, notes] = CHORDS[bar % 4];
  // Breathe for a beat before each scene change so the cut hits harder.
  const breath = SHOTS.some((s) => s.at > t && s.at - t <= BEAT + 1e-6 && s.at < end);
  if (!breath) put(K, t, 0.9);
  if (inBar % 2 === 1) put(C, t, 0.55, -0.1);
  put(HC, t + BEAT / 2, 0.38, 0.35);
  put(HC, t + BEAT * 0.75, 0.16, 0.35);
  if (inBar === 3) put(HO, t + BEAT / 2, 0.22, -0.3);
  // Bass: root on the beat and a syncopated octave.
  put(bassNote(root - 12, 0.18), t, 0.42);
  if (inBar === 1 || inBar === 3) put(bassNote(root, 0.1), t + BEAT * 0.75, 0.25);
  // Plucked chord stabs on the off-beats.
  if (inBar === 0 || inBar === 2) put(pluck(notes, 0.25), t + BEAT / 2, 0.55, inBar === 0 ? -0.25 : 0.25);
  if (inBar === 3) put(pluck(notes.map((n) => n + 12), 0.2), t + BEAT * 0.75, 0.3, 0.2);
}
// End: the groove stops on the logo; one ringing chord and a long pad.
put(pad([41, 53, 57, 60, 64, 67], TOTAL - end + 0.5, 1.3), end, 1);
mkdirSync(MEDIA, { recursive: true });
wav(join(MEDIA, "music.wav"), L, R);

// ---------- effects and cues ----------
const dir = join(OUT, "sfx");
mkdirSync(dir, { recursive: true });
const SOUNDS = {
  whoosh: () => stereo(whoosh(0.55, 350, 2600, 700), 0.6, true),
  swish: () => stereo(whoosh(0.28, 900, 5000, 2000, 0.8), -0.5, true),
  swoosh: () => stereo(whoosh(0.75, 200, 3200, 500, 1.1), -0.7, true),
  click: () => stereo(click(), 0.1), key: () => stereo(key(), 0), pop: () => stereo(pop(), 0), drop: () => stereo(drop(), 0),
  tick: () => stereo(tick(), 0.2), ding: () => stereo(ding(), 0), snip: () => stereo(snip(), 0), riser: () => stereo(riser(), 0), hit: () => stereo(hit(), 0),
};
for (const [name, make] of Object.entries(SOUNDS)) wav(join(dir, `${name}.wav`), ...make());
const cues = SFX.map(([shot, t, sound, gain]) => {
  if (!SOUNDS[sound]) throw new Error(`edit/sfx.js: no sound "${sound}"`);
  return { t: +place(shot, t).toFixed(3), file: `${sound}.wav`, gain };
});
writeFileSync(join(dir, "cues.json"), JSON.stringify(cues, null, 1));
console.log(`music.wav (${TOTAL.toFixed(1)} s, 120 BPM) and ${Object.keys(SOUNDS).length} sounds; ${cues.length} cues`);
