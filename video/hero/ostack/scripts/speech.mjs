// Places every spoken phrase on the timeline from word timings, and writes edit/speech.js. Headlines, glass scenes
// and the music ducking are all timed from it. Word timings live in media/words/: <shot id>.json for a clip (times
// from the start of the source file), <file>.json for narration. Accepted shapes: speech to text or forced alignment
// ({ words: [{ text, start, end }] }), Whisper ({ segments: [{ words: [{ word, start, end }] }] }), or a
// plain [{ text, start, end }]. Usage: node scripts/speech.mjs
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { SHOTS, NARRATION, kept, place } from "../edit/timeline.js";
import { MEDIA, ROOT } from "./lib/config.mjs";

function words(file) {
  const data = JSON.parse(readFileSync(file, "utf8"));
  if (!Array.isArray(data) && data.clock != null && data.clock !== "source") {
    throw new Error(`Word timings at ${file} use ${JSON.stringify(data.clock)} clock; shot and narration files need uncut source-clock times. Transcribe the original source audio (see the transcribe step).`);
  }
  const list = Array.isArray(data) ? data : data.words ?? (data.segments ?? []).flatMap((s) => s.words ?? []);
  return list.filter((w) => (w.type ?? "word") === "word")
    .map((w) => ({ t: String(w.text ?? w.word ?? "").trim(), s: Number(w.start ?? w.start_time), e: Number(w.end ?? w.end_time) }))
    .filter((w) => w.t && Number.isFinite(w.s) && Number.isFinite(w.e));
}

// A clip's words are on its source clock: words in a removed stretch are dropped, the rest move through the cuts.
const sources = [
  ...SHOTS.filter((shot) => shot.kind === "clip" && !shot.mute).map((shot) => ({ file: `${shot.id}.json`, keep: (t) => kept(shot.id, t), at: (t) => place(shot.id, t) })),
  // A replacement speech track is cut off where its shot ends, so words past that are dropped.
  ...NARRATION.map((line) => ({ file: `${line.file}.json`, keep: (t) => !line.len || t < line.len, at: (t) => line.at + t })),
];
const placed = [];
for (const source of sources) {
  const file = join(MEDIA, "words", source.file);
  if (!existsSync(file)) { console.warn(`No word timings at ${file}: transcribe it first (see the transcribe step).`); continue; }
  for (const w of words(file)) {
    if (!source.keep((w.s + w.e) / 2)) continue;
    placed.push({ t: w.t, s: +source.at(w.s).toFixed(3), e: +source.at(w.e).toFixed(3) });
  }
}
placed.sort((a, b) => a.s - b.s);
// A phrase ends at a sentence end or a breath longer than 0.45s.
const phrases = [];
for (const w of placed) {
  const last = phrases.at(-1), prev = last?.words.at(-1);
  if (!last || w.s - prev.e > 0.45 || /[.?!]$/.test(prev.t)) phrases.push({ s: w.s, e: w.e, words: [w] });
  else { last.words.push(w); last.e = w.e; }
}
const SPEECH = phrases.map((p) => ({ s: p.s, e: p.e, text: p.words.map((w) => w.t).join(" "), words: p.words }));
writeFileSync(join(ROOT, "edit/speech.js"), `// Written by scripts/speech.mjs from word timings. Do not edit by hand.\nexport const SPEECH = ${JSON.stringify(SPEECH)};\n`);
for (const p of SPEECH) console.log(`${p.s.toFixed(2)}-${p.e.toFixed(2)}  ${p.text}`);
console.log(`${SPEECH.length} phrases written to edit/speech.js`);
