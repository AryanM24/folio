// Gathers the measurable evidence about a reference video and checks the reference.json and style.json you write
// from it. It uses ffmpeg only: no model, no paid tool. You supply what it cannot measure, by reading the sheets.
//
// Run from the video folder, or pass --dir <video folder>. --id may be left out when references/ holds one folder.
//   node scripts/teardown.mjs probe <video> --id <id> [--url <link>] [--author <handle>] [--posted-at <date>] [--no-copy]
//   node scripts/teardown.mjs probe --url <link> --id <id>          (no file: records the link, marks frames and audio unseen)
//   node scripts/teardown.mjs shots [--threshold 0.3] [--min-shot 0.25]
//   node scripts/teardown.mjs sheet [--from <s> --to <s>] [--fps 4] [--font <file>]
//   node scripts/teardown.mjs frame --at <s> [--grid] [--region x0,y0,x1,y1]
//   node scripts/teardown.mjs audio [--noise -35] [--min-silence 0.25]
//   node scripts/teardown.mjs words --file <words.json>
//   node scripts/teardown.mjs write --reference <file> --style <file>
//   node scripts/teardown.mjs check
import { createHash } from "node:crypto";
import { closeSync, copyFileSync, existsSync, mkdirSync, openSync, readFileSync, readSync, readdirSync, writeFileSync } from "node:fs";
import { extname, join, relative, resolve } from "node:path";
import { measuredBlock, untimedText, validateReference, validateStyle } from "./teardown-contract.mjs";
import { importWords, parseProbe, platformOf } from "./teardown-measure.mjs";
import { FF, analyseAudio, contactSheets, detectShots, fullFrame, labelFont, regionColours, run } from "./teardown-media.mjs";

const [command, ...rest] = process.argv.slice(2);
const FLAGS = new Set(["no-copy", "grid"]), options = {}, positional = [];
for (let i = 0; i < rest.length; i++) {
  if (!rest[i].startsWith("--")) { positional.push(rest[i]); continue; }
  const name = rest[i].slice(2);
  options[name] = FLAGS.has(name) ? true : rest[++i];
}
const fail = (message) => { console.error(message); process.exit(1); };
const number = (name, fallback) => {
  if (options[name] === undefined) return fallback;
  const value = Number(options[name]);
  return Number.isFinite(value) ? value : fail(`--${name} must be a number, got ${options[name]}`);
};
const dir = resolve(options.dir ?? ".");
const slash = (path) => path.split("\\").join("/");
const readJson = (path, what) => {
  if (!existsSync(path)) fail(`${what} not found at ${path}`);
  try { return JSON.parse(readFileSync(path, "utf8")); } catch (error) { return fail(`${what} is not valid JSON (${path}): ${error.message}`); }
};
const writeJson = (path, value) => writeFileSync(path, `${JSON.stringify(value, null, 2)}\n`);

// An id names one folder under references/, so it must be a single path component: never empty, ".", ".." or a path.
function safeId(id, where) {
  const value = String(id);
  if (!value || value === "." || value === ".." || /[/\\\0]/.test(value)) fail(`${where} "${value}" is not a usable reference id: it must name one folder under references/, without "/", "\\" or NUL, and not be empty, "." or "..". Pass --id with a plain name such as ref-1.`);
  return value;
}
function referenceId() {
  if (options.id !== undefined) return safeId(options.id, "--id");
  const root = join(dir, "references");
  const found = existsSync(root) ? readdirSync(root, { withFileTypes: true }).filter((entry) => entry.isDirectory()).map((entry) => entry.name) : [];
  if (found.length === 1) return found[0];
  return fail(found.length ? `Pass --id: references/ holds ${found.join(", ")}` : `No reference in ${root}. Run probe first.`);
}
function sha256(path) {
  const hash = createHash("sha256"), buffer = Buffer.alloc(1 << 20), fd = openSync(path, "r");
  for (let read; (read = readSync(fd, buffer, 0, buffer.length, null)) > 0;) hash.update(buffer.subarray(0, read));
  closeSync(fd);
  return hash.digest("hex");
}
// Everything the later steps need: the folder, the measurements so far, the draft reference and the source file.
function open(needVideo = true, needState = true) {
  const id = referenceId(), folder = join(dir, "references", id);
  const state = existsSync(join(folder, "teardown.json")) ? readJson(join(folder, "teardown.json"), "teardown.json") : needState ? null : {};
  if (!state) fail(`references/${id}/ has no teardown.json. Run probe first.`);
  const reference = readJson(join(folder, "reference.json"), "reference.json");
  const video = reference.source?.file ? join(dir, reference.source.file) : null;
  if (needVideo && (!video || !existsSync(video))) fail(video ? `Source video missing at ${video}. Run probe again with the file.` : "This reference has no downloaded file, so frames and audio cannot be inspected. Record them in unseen.");
  // Each measuring step saves its numbers twice: in teardown.json, and in the reference's `measured` block that readers use.
  const save = () => {
    writeJson(join(folder, "teardown.json"), state);
    writeJson(join(folder, "reference.json"), withMeasured(reference, state));
  };
  return { id, folder, state, reference, video, save };
}
// The script's measurements replace the same fields of an earlier block; fields from a step not run here are kept.
function withMeasured(reference, state) {
  const { measured, ...rest } = reference, block = measuredBlock(state, reference.transcript?.words);
  // Speech numbers always follow the current word timings, so the earlier ones never outlive a new transcript.
  const { speechStart, speechEnd, wordCount, wordsPerSecond, ...earlier } = measured ?? {};
  const merged = { ...earlier, ...block };
  return Object.keys(merged).length ? { ...rest, measured: merged } : rest;
}

function probe() {
  const input = positional[0], url = options.url ?? null;
  if (!input && !url) fail("Usage: teardown.mjs probe <video> --id <id> [--url <link>], or probe --url <link> --id <id>");
  if (input && !existsSync(input)) fail(`Video not found: ${input}`);
  const id = options.id !== undefined ? safeId(options.id, "--id")
    : input ? safeId(slash(input).split("/").pop().replace(/\.[^.]+$/, "").replace(/[^A-Za-z0-9._-]+/g, "-"), "The id from the file name") : fail("Pass --id with --url.");
  const folder = join(dir, "references", id);
  mkdirSync(folder, { recursive: true });
  const platform = options.platform ?? (url ? platformOf(url) : "file");
  if (!platform) fail(`Could not tell the platform from ${url}. Pass --platform tiktok, instagram, youtube or x.`);
  const previous = existsSync(join(folder, "reference.json")) ? readJson(join(folder, "reference.json"), "reference.json") : {};
  let file = null, hash = null, media = null;
  if (input) {
    const text = run(["-i", input]).stderr;
    media = parseProbe(text);
    if (!media.seconds || !media.width) fail(`ffmpeg (${FF}) could not read a video stream in ${input}.`);
    // The picture often ends a few frames before the sound. Sheets stop at the last frame, so count the frames.
    const frames = Number(run(["-stats", "-i", input, "-map", "0:v:0", "-c", "copy", "-f", "null", "-"]).stderr.match(/frame=\s*(\d+)(?![\s\S]*frame=)/)?.[1] ?? 0);
    media.pictureSeconds = frames && media.fps ? Math.min(media.seconds, +(frames / media.fps).toFixed(3)) : media.seconds;
    const target = options["no-copy"] ? resolve(input) : join(folder, `source${(extname(input) || ".mp4").toLowerCase()}`);
    if (!options["no-copy"] && resolve(input) !== target) copyFileSync(input, target);
    file = slash(relative(dir, target));
    hash = sha256(target);
  }
  const reference = {
    version: 1, id,
    ...previous,
    source: {
      url: null, author: null, postedAt: null, ...previous.source,
      ...(url ? { url } : {}), platform,
      ...(options.author ? { author: options.author } : {}), ...(options["posted-at"] ? { postedAt: options["posted-at"] } : {}),
      capturedAt: new Date().toISOString().replace(/\.\d+Z$/, "Z"), file, sha256: hash,
    },
    metrics: { views: null, likes: null, comments: null, shares: null, saves: null, ...previous.metrics },
    media: { hasSpeech: false, language: null, ...previous.media, seconds: media?.seconds ?? previous.media?.seconds ?? null, width: media?.width ?? previous.media?.width ?? null, height: media?.height ?? previous.media?.height ?? null, fps: media?.fps ?? previous.media?.fps ?? null },
    transcript: previous.transcript ?? { text: "", words: [] },
    hook: previous.hook ?? null,
    beats: previous.beats ?? [],
    formula: previous.formula ?? "",
    productFirstSeen: previous.productFirstSeen ?? null,
    style: `references/${id}/style.json`,
    // A new file makes the earlier measurements stale. They are stored again as the steps run.
    ...(file ? { measured: undefined } : {}),
    unseen: file ? (previous.unseen ?? []).filter((item) => item !== "frames" && item !== "audio") : [...new Set([...(previous.unseen ?? []), "frames", "audio"])],
  };
  writeJson(join(folder, "reference.json"), reference);
  writeJson(join(folder, "teardown.json"), { id, probe: media ? { ...media, file, sha256: hash } : null });
  console.log(`references/${id}/ created${file ? `; source at ${file}` : "; no file, frames and audio are unseen"}`);
  if (media) {
    console.log(`${media.seconds}s, ${media.width}x${media.height}, ${media.fps} fps, ${media.audio ? `audio ${media.audio.hz} Hz ${media.audio.channels === 1 ? "mono" : media.audio.channels === 2 ? "stereo" : media.audio.channels}` : "no audio stream"}`);
    console.log(`sha256 ${hash}`);
  }
}

function shots() {
  const t = open(), seconds = t.state.probe.seconds;
  const found = detectShots(t.video, seconds, { threshold: number("threshold", 0.3), minShot: number("min-shot", 0.25) });
  t.state.shots = found;
  t.save();
  console.log(`${found.cuts.length} cuts at threshold ${found.threshold}; ${found.shots.length} shots, mean ${found.meanShotSeconds}s, median ${found.medianShotSeconds}s`);
  for (const [i, shot] of found.shots.entries()) console.log(`  shot ${i + 1}: ${shot.start.toFixed(2)}–${shot.end.toFixed(2)} (${shot.seconds.toFixed(2)}s)${i ? `  cut score ${found.cuts[i - 1].score}` : ""}`);
  if (found.near.length) console.log(`strongest changes not counted as cuts (time, score): ${found.near.map((n) => `${n.time.toFixed(2)}s ${n.score}`).join(", ")}`);
  console.log(found.cuts.length ? "Check each cut on a 4 fps strip: an animated move can score as a cut, and a soft dissolve can be missed."
    : "No hard cut found. Either this is one continuous take, or scenes change by animation or dissolve: check the times above on 4 fps strips and count scene changes yourself.");
}

function sheet() {
  const t = open(), font = labelFont(options.font);
  const pages = contactSheets(t.video, t.folder, t.state.probe, { from: options.from === undefined ? null : number("from"), to: options.to === undefined ? null : number("to"), fps: options.fps === undefined ? null : number("fps"), font });
  t.state.sheets = [...(t.state.sheets ?? []).filter((old) => !pages.some((page) => page.file === old.file)), ...pages];
  t.save();
  for (const page of pages) console.log(`references/${t.id}/${page.file}: ${page.from}s to ${page.to}s, one tile every ${page.step}s, ${page.columns} across, read left to right then down`);
  if (!font) console.log("No label font found, so tiles carry no timestamp. Count tiles from the times above, or pass --font <file.ttf>.");
}

function frame() {
  const t = open(), at = number("at"), font = labelFont(options.font);
  if (at === undefined || at < 0 || at > t.state.probe.seconds) fail(`frame: --at must be between 0 and ${t.state.probe.seconds}`);
  if (options.region) {
    const region = String(options.region).split(",").map(Number);
    if (region.length !== 4 || region.some((v) => !(v >= 0 && v <= 1)) || region[2] <= region[0] || region[3] <= region[1]) fail("frame: --region is x0,y0,x1,y1 as fractions from 0 to 1, top left then bottom right");
    console.log(`colours in ${options.region} at ${at}s, by share of the region:`);
    for (const { color, share } of regionColours(t.video, t.state.probe, at, region)) console.log(`  ${color}  ${(share * 100).toFixed(1)}%`);
    return;
  }
  const file = fullFrame(t.video, t.folder, t.state.probe, at, { grid: Boolean(options.grid), font });
  console.log(`references/${t.id}/${file}: ${t.state.probe.width}x${t.state.probe.height}${options.grid ? ", grid lines every 0.1 of width and height" : ""}`);
}

function audio() {
  const t = open();
  if (!t.state.probe.audio) {
    t.state.audio = null;
    t.save();
    return console.log("No audio stream. Set every beat's audio to \"silence\" and leave the transcript empty.");
  }
  const found = analyseAudio(t.video, t.folder, t.state.probe.seconds, { noise: number("noise", -35), minimum: number("min-silence", 0.25) });
  t.state.audio = found;
  t.save();
  console.log(`references/${t.id}/${found.file}: mono 16 kHz for transcription`);
  console.log(`loudness ${found.lufs} LUFS, true peak ${found.truePeak} dBFS, mean ${found.meanDb} dB, max ${found.maxDb} dB`);
  console.log(`silences of ${found.minimumSeconds}s or more below ${found.noiseDb} dB: ${found.silences.map((gap) => `${gap.start.toFixed(2)}–${gap.end.toFixed(2)}`).join(", ") || "none"} (${(found.silentShare * 100).toFixed(1)}% of the video)`);
}

function words() {
  if (!options.file) fail("Usage: teardown.mjs words --file <words.json>");
  const t = open(false);
  let found;
  try { found = importWords(readJson(resolve(options.file), "words file")); } catch (error) { fail(error.message); }
  const seconds = t.reference.media?.seconds;
  if (seconds && found.words.length && found.words.at(-1).end > seconds + 0.5) fail(`words: the last word ends at ${found.words.at(-1).end}s but the video is ${seconds}s. These timings are for a different file.`);
  t.reference.transcript = { ...t.reference.transcript, text: found.text, words: found.words };
  t.reference.media = { ...t.reference.media, hasSpeech: found.words.length > 0, language: found.language ?? t.reference.media?.language ?? null };
  writeJson(join(t.folder, "reference.json"), withMeasured(t.reference, t.state));
  console.log(`${found.words.length} words imported into references/${t.id}/reference.json; ${found.clamped} zero-length stretched to 0.04s, ${found.shifted} moved to clear the word before; language ${found.language ?? "unknown"}`);
  if (found.words.length) console.log(`speech runs ${found.words[0].start}s to ${found.words.at(-1).end}s, ${(found.words.length / (found.words.at(-1).end - found.words[0].start)).toFixed(1)} words a second`);
}

// Cross-checks that need the folder: the hash still matches and the style file is where the reference says.
function folderProblems(t, reference, style) {
  const problems = [...validateReference(reference).map((e) => `reference.json ${e}`), ...validateStyle(style).map((e) => `style.json ${e}`)];
  if (reference.id !== t.id) problems.push(`reference.json id: is "${reference.id}" but the folder is references/${t.id}/`);
  if (typeof reference.style === "string" && reference.style !== `references/${t.id}/style.json`) problems.push(`reference.json style: must be references/${t.id}/style.json, got ${reference.style}`);
  const source = reference.source?.file ? join(dir, reference.source.file) : null;
  if (source && existsSync(source) && sha256(source) !== reference.source.sha256) problems.push(`reference.json source.sha256: does not match ${reference.source.file}; run probe again`);
  return problems;
}
function report(t, reference, style) {
  const measured = t.state.shots?.meanShotSeconds, written = style.cuts?.meanShotSeconds;
  if (measured && written && Math.abs(written - measured) / measured > 0.25) console.log(`note: style.json cuts.meanShotSeconds is ${written}; the shots step measured ${measured}. Keep yours only if you corrected false or missed cuts.`);
  const noLook = reference.beats.filter((beat) => !beat.look).map((beat) => beat.id);
  if (noLook.length) console.log(`note: no look on ${noLook.join(", ")}. A remake is generated from look (lens, subject position, foreground, light, gaze, text timing); without it only the edit style can be matched.`);
  const untimed = untimedText(reference.beats);
  if (untimed.length) console.log(`note: on-screen text without from and to on ${untimed.join(", ")}. Write each item as { text, from, to, position }, with times read from a 4 fps strip; a remake cannot place untimed text.`);
  const block = reference.measured ?? {}, missing = [block.cuts === undefined && "shots", block.hasAudio === undefined && "audio"].filter(Boolean);
  if (missing.length && reference.source?.file) console.log(`note: reference.json measured has nothing from ${missing.join(" or ")}. Run ${missing.join(" and ")}, so cut times, loudness and silences travel with the file.`);
  if (reference.source?.file && !existsSync(join(dir, reference.source.file))) console.log(`note: ${reference.source.file} is not on this machine, so its hash was not rechecked.`);
  console.log(`ok: references/${t.id}/ has ${reference.beats.length} beats over ${reference.media.seconds ?? "unknown"}s, ${reference.transcript.words.length} words, captions ${style.captions?.enabled === false ? "off" : style.captions ? "recorded" : "left to the house default"}`);
}

function write() {
  if (!options.reference || !options.style) fail("Usage: teardown.mjs write --reference <file> --style <file>");
  const t = open(false), mine = readJson(resolve(options.reference), "reference file"), style = readJson(resolve(options.style), "style file");
  const draft = t.reference, measured = t.state.probe;
  // What the script measured wins over what was typed: the source record, the picture size and length, and word timings.
  const reference = {
    ...draft, ...mine, version: 1, id: t.id,
    source: { ...draft.source, ...mine.source, file: draft.source.file, sha256: draft.source.sha256, capturedAt: draft.source.capturedAt },
    metrics: { ...draft.metrics, ...mine.metrics },
    media: { ...draft.media, ...mine.media, ...(measured ? { seconds: measured.seconds, width: measured.width, height: measured.height, fps: measured.fps } : {}) },
    transcript: draft.transcript?.words?.length ? { ...mine.transcript, ...draft.transcript } : (mine.transcript ?? draft.transcript),
    style: `references/${t.id}/style.json`,
    unseen: mine.unseen ?? draft.unseen ?? [],
  };
  // The measured block comes from the script only: one typed in the draft is dropped, the stored one is refreshed.
  delete reference.measured;
  if (draft.measured) reference.measured = draft.measured;
  Object.assign(reference, withMeasured(reference, t.state));
  const full = { version: 1, name: t.id, ...style };
  if (measured && full.canvas === undefined) full.canvas = { width: measured.width, height: measured.height, fps: measured.fps };
  if (t.state.shots && full.cuts && full.cuts.meanShotSeconds === undefined) full.cuts = { ...full.cuts, meanShotSeconds: t.state.shots.meanShotSeconds };
  const problems = folderProblems(t, reference, full);
  if (problems.length) fail(`Nothing written. Fix ${problems.length} problem${problems.length > 1 ? "s" : ""}:\n${problems.map((p) => `  ${p}`).join("\n")}`);
  writeJson(join(t.folder, "reference.json"), reference);
  writeJson(join(t.folder, "style.json"), full);
  report(t, reference, full);
}

function check() {
  // A folder written by another tool has no teardown.json; it is still checked against the contract.
  const t = open(false, false), style = readJson(join(t.folder, "style.json"), "style.json");
  const problems = folderProblems(t, t.reference, style);
  if (problems.length) fail(`references/${t.id}/ has ${problems.length} problem${problems.length > 1 ? "s" : ""}:\n${problems.map((p) => `  ${p}`).join("\n")}`);
  report(t, t.reference, style);
}

const commands = { probe, shots, sheet, frame, audio, words, write, check };
if (!commands[command]) fail(`Usage: node scripts/teardown.mjs <${Object.keys(commands).join("|")}> [--dir <video folder>] [--id <id>]. See the header of this file.`);
try { commands[command](); } catch (error) { fail(error.message); }
