// Turns ffmpeg's text output and a transcription result into numbers the teardown records. Pure: no files, no
// ffmpeg, no exit, so the tests can run it anywhere.
import { MIN_WORD_SECONDS } from "./teardown-contract.mjs";

const r3 = (n) => Math.round(n * 1000) / 1000;
// Transcription returns three-letter codes; the contract's example uses two.
const LANGUAGES = { eng: "en", spa: "es", fra: "fr", fre: "fr", deu: "de", ger: "de", por: "pt", ita: "it", nld: "nl", jpn: "ja", kor: "ko", zho: "zh", cmn: "zh", hin: "hi", ara: "ar", rus: "ru", tur: "tr", pol: "pl", ind: "id" };

/**
 * Word timings from a transcription result, in order. Accepts `{ result: { words } }`, `{ words }` or a bare list,
 * with the word under `text` or `word`. Spacing and audio-event entries are dropped. A zero-length word is stretched
 * to 0.04s, and a word that would then overlap the one before it starts where that one ends.
 */
export function importWords(input) {
  const body = input?.result ?? input;
  const list = Array.isArray(body) ? body : body?.words ?? body?.segments;
  if (!Array.isArray(list)) throw new Error("words: expected a list at result.words, words or segments");
  const words = [];
  let previousEnd = 0, clamped = 0, shifted = 0;
  list.forEach((entry, i) => {
    if (entry?.type && entry.type !== "word") return;
    const text = String(entry?.word ?? entry?.text ?? "").trim();
    if (!text) return;
    if (!Number.isFinite(entry.start) || !Number.isFinite(entry.end)) throw new Error(`words[${i}]: start and end must be numbers ("${text}")`);
    if (entry.start < (words.at(-1)?.source ?? 0)) throw new Error(`words[${i}]: "${text}" starts at ${entry.start}, before the word ahead of it; the list must be in spoken order`);
    let start = Math.max(0, entry.start);
    if (start < previousEnd) { start = previousEnd; shifted++; }
    let end = entry.end;
    if (end - start < MIN_WORD_SECONDS) { end = start + MIN_WORD_SECONDS; clamped++; }
    words.push({ word: text, start: r3(start), end: r3(end), source: entry.start });
    previousEnd = r3(end);
  });
  for (const word of words) delete word.source;
  const code = body?.language_code ?? body?.language ?? null;
  return {
    text: typeof body?.text === "string" && body.text.trim() ? body.text.trim() : words.map((w) => w.word).join(" "),
    words,
    language: code ? (LANGUAGES[String(code).toLowerCase()] ?? String(code).toLowerCase()) : null,
    clamped,
    shifted,
  };
}

/** Duration, picture size, frame rate and audio, from the text `ffmpeg -i <file>` prints. */
export function parseProbe(text) {
  const [, h, m, s] = text.match(/Duration: (\d+):(\d+):([\d.]+)/) ?? [];
  const video = text.match(/Stream #.*Video:.*/)?.[0] ?? "";
  const audio = text.match(/Stream #.*Audio: .*?, (\d+) Hz, ([^,\n]+)/);
  let [, width, height] = (video.match(/, (\d{2,5})x(\d{2,5})/) ?? []).map(Number);
  // Phone footage is often stored sideways with a rotation flag; report the size as it plays.
  const turn = Math.abs(Number(text.match(/rotation of (-?[\d.]+) degrees/)?.[1] ?? 0)) % 180;
  if (Math.abs(turn - 90) < 1) [width, height] = [height, width];
  return {
    seconds: h ? Number(h) * 3600 + Number(m) * 60 + Number(s) : 0,
    width: width || 0,
    height: height || 0,
    fps: Number(video.match(/, ([\d.]+) fps/)?.[1] ?? video.match(/, ([\d.]+) tbr/)?.[1] ?? 0),
    audio: audio ? { hz: Number(audio[1]), channels: /mono/.test(audio[2]) ? 1 : /stereo/.test(audio[2]) ? 2 : audio[2].trim() } : null,
  };
}

/** Per-frame scene scores from `select='gte(scene,0)',metadata=print:file=-`. */
export function parseSceneScores(text) {
  const scores = [];
  let time = null;
  for (const line of text.split("\n")) {
    const t = line.match(/pts_time:([\d.]+)/);
    if (t) { time = Number(t[1]); continue; }
    const score = line.match(/lavfi\.scene_score=([\d.]+)/);
    if (score && time !== null) scores.push({ time, score: Number(score[1]) });
  }
  return scores;
}

/**
 * Cuts and shots from scene scores. A frame is a cut when its score reaches `threshold`. Animated transitions score
 * high for several frames in a row, so cuts closer together than `minShot` collapse into the strongest one.
 */
export function shotsFromScores(scores, seconds, { threshold = 0.3, minShot = 0.25 } = {}) {
  const cuts = [];
  for (const { time, score } of scores) {
    if (score < threshold || time < minShot || seconds - time < minShot) continue;
    const last = cuts.at(-1);
    if (last && time - last.time < minShot) { if (score > last.score) Object.assign(last, { time, score }); continue; }
    cuts.push({ time, score });
  }
  const edges = [0, ...cuts.map((cut) => cut.time), seconds];
  const shots = edges.slice(1).map((end, i) => ({ start: r3(edges[i]), end: r3(end), seconds: r3(end - edges[i]) }));
  const lengths = shots.map((shot) => shot.seconds).sort((a, b) => a - b);
  return {
    threshold,
    cuts: cuts.map((cut) => ({ time: r3(cut.time), score: r3(cut.score) })),
    shots,
    meanShotSeconds: r3(seconds / shots.length),
    medianShotSeconds: r3(lengths[Math.floor(lengths.length / 2)]),
    // The strongest changes that were not counted, at least 0.5s apart: the places to check on a 4 fps strip.
    // Motion graphics often have no hard cut at all, and their scene changes show up only here.
    near: strongest(scores.filter(({ score }) => score < threshold && score >= 0.02), 10),
  };
}

function strongest(scores, limit) {
  const picked = [];
  for (const item of [...scores].sort((a, b) => b.score - a.score)) {
    if (picked.length >= limit) break;
    if (picked.every((other) => Math.abs(other.time - item.time) >= 0.5)) picked.push(item);
  }
  return picked.sort((a, b) => a.time - b.time).map(({ time, score }) => ({ time: r3(time), score: r3(score) }));
}

/** Silences from ffmpeg's silencedetect log. A silence still open at the end of the file runs to `seconds`. */
export function parseSilences(text, seconds, minimum = 0.25) {
  const gaps = [];
  let open = null;
  for (const line of text.split("\n")) {
    const start = line.match(/silence_start: (-?[\d.]+)/), end = line.match(/silence_end: ([\d.]+)/);
    if (start) open = Math.max(0, Number(start[1]));
    if (end && open !== null) { gaps.push([open, Number(end[1])]); open = null; }
  }
  if (open !== null && seconds > open) gaps.push([open, seconds]);
  return gaps.filter(([a, b]) => b - a >= minimum - 1e-6).map(([a, b]) => ({ start: r3(a), end: r3(b), seconds: r3(b - a) }));
}

/** Integrated loudness, true peak, mean and peak level from ebur128 and volumedetect logs. */
export function parseLoudness(text) {
  const last = (re) => text.match(new RegExp(re, "g"))?.at(-1)?.match(/-?[\d.]+|-inf/g)?.at(-1);
  const number = (v) => (v === undefined ? null : v === "-inf" ? -Infinity : Number(v));
  return {
    lufs: number(last("I:\\s+(-?[\\d.]+) LUFS")),
    truePeak: number(last("Peak:\\s+(-?[\\d.]+|-inf) dBFS")),
    meanDb: number(last("mean_volume: (-?[\\d.]+|-inf) dB")),
    maxDb: number(last("max_volume: (-?[\\d.]+|-inf) dB")),
  };
}

/** Platform for a link, from its host. */
export function platformOf(url) {
  let host = "";
  try { host = new URL(url).hostname.replace(/^(www|m|vm|vt)\./, ""); } catch { return null; }
  if (/tiktok\.com$/.test(host)) return "tiktok";
  if (/instagram\.com$/.test(host)) return "instagram";
  if (/youtube\.com$|youtu\.be$/.test(host)) return "youtube";
  if (/^(x|twitter)\.com$/.test(host)) return "x";
  return null;
}

/** Tile grid for a contact sheet: wide tiles for landscape, more columns for portrait. At most 24 tiles a sheet. */
export function sheetLayout(width, height) {
  const portrait = height > width;
  const tile = portrait ? { width: 270, height: Math.round(270 * height / width / 2) * 2 } : { width: 480, height: Math.round(480 * height / width / 2) * 2 };
  return portrait ? { ...tile, columns: 6, rows: 4 } : { ...tile, columns: 4, rows: 6 };
}
