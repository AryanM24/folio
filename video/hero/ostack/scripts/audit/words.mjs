// The clipped-word check, for any video with cuts. Every word of a clip's transcript that survives the cuts must
// still be heard, in order, in the finished audio. A cut that clips a quietly trailing word ("easy") shows up here.
// Transcribe output/mix.wav with the same tool you used for the clips (see the transcribe step) and save it as
// media/words/final.json, then run: node scripts/audit/words.mjs
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { NARRATION, SHOTS, kept } from "../../edit/timeline.js";
import { fail, MEDIA } from "../lib/config.mjs";

const read = (file) => {
  const data = JSON.parse(readFileSync(file, "utf8"));
  const list = Array.isArray(data) ? data : data.words ?? (data.segments ?? []).flatMap((s) => s.words ?? []);
  return list.filter((w) => (w.type ?? "word") === "word").map((w) => ({ t: String(w.text ?? w.word ?? ""), s: Number(w.start), e: Number(w.end) }));
};
const norm = (w) => w.toLowerCase().replace(/[^a-z0-9]/g, "");
const final = join(MEDIA, "words", "final.json");
if (!existsSync(final)) fail(`Transcribe output/mix.wav and save it as ${final} first.`);
// A shot whose speech was replaced is heard through the replacement, so its words come from that track, up to the
// end of the shot. Everything is put in output order before it is compared.
const replaced = Object.fromEntries(NARRATION.filter((line) => line.shot).map((line) => [line.shot, line]));
const wordsOf = (shot) => {
  const line = replaced[shot.id], file = join(MEDIA, "words", `${line ? line.file : shot.id}.json`);
  if ((!line && shot.mute) || !existsSync(file)) return [];
  return read(file).filter((w) => (line ? (w.s + w.e) / 2 < line.len : kept(shot.id, (w.s + w.e) / 2))).map((w) => norm(w.t));
};
const expected = SHOTS.filter((shot) => shot.kind === "clip").flatMap(wordsOf).filter(Boolean);
const heard = read(final).map((w) => norm(w.t)).filter(Boolean);
const missing = [];
let j = 0;
for (const word of expected) {
  const k = heard.indexOf(word, j);
  if (k < 0) missing.push(word);
  else j = k + 1;
}
console.log(`${expected.length - missing.length} of ${expected.length} kept words heard in the finished audio`);
if (missing.length) { console.log(`missing after the cuts: ${missing.join(" ")}`); process.exit(1); }
