// Builds the soundtrack from the one timeline: the camera's own voice (centred in both ears, level-matched, nothing
// else done to it), generated narration, the end clip's sound kept low, the whooshes, and music only when the edit
// asks for it, ducked under every phrase. Then one static gain to -14 LUFS and a peak limiter, so nothing pumps.
// edit/style.json may set the music level, how far it ducks under speech, and the whoosh level.
// Writes output/mix.wav. Usage: node scripts/mix.mjs
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { SHOTS, NARRATION, MUSIC, TOTAL } from "../edit/timeline.js";
import { SPEECH } from "../edit/speech.js";
import { fail, MEDIA, OUT } from "./lib/config.mjs";
import { centerVoice, ffmpeg, loudness } from "./lib/ffmpeg.mjs";
import { loadStyle } from "./lib/style.mjs";

const sound = (await loadStyle())?.style.sound ?? null;

const inputs = [], filters = [], labels = [];
const add = (file, chain) => {
  const i = inputs.length / 2;
  inputs.push("-i", file);
  filters.push(`[${i}:a]aresample=48000,${chain}[a${i}]`);
  labels.push(`[a${i}]`);
};
const delay = (t) => `adelay=${Math.round(t * 1000)}:all=1`;
// One static gain to a target, measured after the pan (copying a mono voice to both ears makes it louder).
const level = (file, pan, target) => (target - loudness(file, pan).lufs).toFixed(2);

for (const shot of SHOTS) {
  const file = join(OUT, "audio", `${shot.id}.wav`);
  if (!existsSync(file) || shot.mute) continue;
  const pan = centerVoice(file);
  if (shot.kind === "clip") {
    add(file, `${pan},afade=t=in:d=0.01,afade=t=out:st=${(shot.len - 0.04).toFixed(3)}:d=0.04,volume=${level(file, pan, -17)}dB,${delay(shot.at)}`);
  } else if (shot.kind === "end") {
    // The end clip's own sound (birds, air), present but low.
    add(file, `${pan},afade=t=in:d=0.8:curve=qsin,afade=t=out:st=${(shot.len - 1.4).toFixed(3)}:d=1.4:curve=qsin,volume=${level(file, pan, -32)}dB,${delay(shot.at)}`);
  }
}
for (const line of NARRATION) {
  const file = join(MEDIA, "narration", line.source ?? `${line.file}.wav`);
  if (!existsSync(file)) fail(`Missing narration ${file}. Generate it (see the narrate step) or remove it from edit/timeline.js.`);
  const pan = centerVoice(file);
  // A replacement speech track stops with its shot, with a short fade so the cut never clicks.
  const within = line.len ? `atrim=0:${line.len.toFixed(3)},afade=t=out:st=${Math.max(0, line.len - 0.04).toFixed(3)}:d=0.04,` : "";
  add(file, `${within}${pan},volume=${level(file, pan, -17)}dB,${delay(line.at)}`);
}
const cues = existsSync(join(OUT, "sfx/cues.json")) ? JSON.parse(readFileSync(join(OUT, "sfx/cues.json"), "utf8")) : [];
// The synthesised whoosh peaks at -26.6 dBFS (measured). A style level is the peak it should have before the mix.
const whoosh = sound?.sfx[0] ? `volume=${(sound.sfx[0].level + 26.6).toFixed(1)}dB,` : "";
// A cue is a time (the house whoosh) or { t, file, gain } from scripts/sound-design.mjs, set 6 dB under its synthesised peak.
for (const c of cues) {
  if (typeof c === "number") add(join(OUT, "sfx/whoosh.wav"), `${whoosh}${delay(c)}`);
  else add(join(OUT, "sfx", c.file), `volume=${(c.gain - 6).toFixed(1)}dB,${delay(c.t)}`);
}
if (MUSIC) {
  // Music sits about 10 dB under the voice in the gaps and about 17 dB under while someone speaks (a volume
  // expression over time with a 0.3s ramp down and 0.5s back up; a sidechain compressor pumps).
  const file = join(MEDIA, MUSIC.file ?? "music.wav");
  if (!existsSync(file)) fail(`Missing music ${file}.`);
  const spans = [];
  for (const p of SPEECH) { const last = spans.at(-1); if (last && p.s - last[1] < 0.7) last[1] = p.e; else spans.push([p.s, p.e]); }
  const speaking = spans.length ? `min(1,${spans.map(([s, e]) => `clip((t-${(s - 0.3).toFixed(2)})/0.3,0,1)*clip((${(e + 0.5).toFixed(2)}-t)/0.5,0,1)`).join("+")})` : "0";
  const start = MUSIC.at ?? 0, from = MUSIC.from ?? 0;
  // House default: the bed at -27 LUFS, dropping to 45% (about 7 dB) under speech. A style sets both.
  const bed = sound?.music?.level ?? (NARRATION.length ? -27 : -20), duck = sound?.music ? 1 - 10 ** (sound.music.duckUnderSpeech / 20) : 0.55;
  add(file, `atrim=${from}:${from + TOTAL - start},asetpts=PTS-STARTPTS,volume=${level(file, "", bed)}dB,afade=t=out:st=${(TOTAL - start - 2).toFixed(2)}:d=2:curve=qsin,${delay(start)},volume='1-${duck.toFixed(3)}*${speaking}':eval=frame`);
}
if (!labels.length) fail("Nothing to mix: no camera audio, narration, whooshes or music.");
const premix = join(OUT, "premix.wav"), mix = join(OUT, "mix.wav");
await ffmpeg([...inputs, "-filter_complex", `${filters.join(";")};${labels.join("")}amix=inputs=${labels.length}:normalize=0:duration=longest:dropout_transition=0[out]`,
  "-map", "[out]", "-t", TOTAL.toFixed(3), "-ac", "2", "-c:a", "pcm_s24le", premix]);
const measured = loudness(premix).lufs;
await ffmpeg(["-i", premix, "-af", `volume=${(-14 - measured).toFixed(2)}dB,alimiter=limit=0.84:attack=1:release=80:level=disabled`, "-c:a", "pcm_s24le", mix]);
const final = loudness(mix);
console.log(`mix ${measured.toFixed(1)} LUFS → ${final.lufs.toFixed(1)} LUFS, true peak ${final.peak.toFixed(1)} dBFS (${labels.length} sources)`);
