#!/usr/bin/env node
// Scores a remake against its reference, one round at a time, so each round fixes the largest remaining gap.
//   node scripts/match.mjs compare --reference <video|image> --ours <video|image> [--round <n>] [--columns 8]
//                                  [--reference-cuts 3.5,6.1] [--our-cuts none]   cut times seen by eye, in seconds
//   node scripts/match.mjs score [--round <n>]
//   node scripts/match.mjs ledger
//   node scripts/match.mjs sheet <out.jpg> "<label>=<image or video>" ... [--at 1] [--font <file.ttf>]
//                                  one labelled tile per option, side by side, for the user to choose from
// `compare` writes match/r<n>/pair.jpg (reference on top, ours below, the same fraction of each running time in
// each column), measures.json and an empty rubric.json, plus each side's own strip and extracted audio. You look at pair.jpg, fill the rubric, then `score` adds
// the round to match/ledger.json and names what to fix next. Nothing here calls a model or a paid tool.
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { analyseAudio, detectShots, labelFont, run } from "./teardown-media.mjs";
import { parseProbe } from "./teardown-measure.mjs";
import { RUBRIC, measuredScores, pictureStats, total, weakest } from "./lib/match-score.mjs";

const ROOT = process.cwd(), DIR = join(ROOT, "match");
const fail = (message) => { console.error(message); process.exit(1); };
const flag = (name, fallback = null) => { const i = process.argv.indexOf(`--${name}`); return i > 0 ? process.argv[i + 1] : fallback; };
const isImage = (file) => /\.(jpe?g|png|webp)$/i.test(file);
const rounds = () => (existsSync(DIR) ? readdirSync(DIR).map((name) => Number(name.match(/^r(\d+)$/)?.[1])).filter(Number.isFinite).sort((a, b) => a - b) : []);

function measure(file, folder, tag) {
  const media = parseProbe(run(["-i", file]).stderr);
  if (!media.width) fail(`${file} has no readable picture.`);
  const still = isImage(file);
  const seconds = still ? 0 : media.seconds;
  // Brightness, saturation and colour balance of every sampled frame, from ffmpeg's signalstats.
  const stats = run(["-v", "error", "-i", file, "-an", "-vf", `${still ? "" : "fps=4,"}scale=160:-2,signalstats,metadata=print:file=-`, "-f", "null", "-"]).stdout;
  const picture = pictureStats(stats);
  const shots = still ? null : detectShots(file, seconds, { threshold: 0.12, minShot: 0.4 });
  let audio = null;
  if (!still && media.audio) {
    // Each side gets its own folder, so one extracted audio.wav does not overwrite the other.
    mkdirSync(join(folder, tag), { recursive: true });
    const a = analyseAudio(file, join(folder, tag), seconds, {});
    audio = { lufs: a.lufs, silentShare: a.silentShare };
  }
  return { tag, file, still, seconds, width: media.width, height: media.height, picture, cuts: shots?.cuts.map((cut) => cut.time) ?? [], motion: shots ? +(shots.near.reduce((sum, item) => sum + item.score, 0) / Math.max(1, shots.near.length)).toFixed(4) : null, audio };
}

function pairSheet(reference, ours, folder, columns) {
  const tile = "scale=270:480:force_original_aspect_ratio=decrease,pad=270:480:(ow-iw)/2:(oh-ih)/2:color=0x202020";
  const row = (m) => (m.still ? `${tile},tile=1x1` : `fps=${(columns / m.seconds).toFixed(5)},${tile},tile=${columns}x1`);
  const strip = (m, name) => {
    const result = run(["-v", "error", "-y", "-i", m.file, "-an", "-vf", row(m), "-frames:v", "1", "-q:v", "3", join(folder, name)]);
    if (result.status !== 0) fail(`Could not read frames from ${m.file}: ${String(result.stderr).trim().split("\n").at(-1)}`);
  };
  strip(reference, "reference.jpg"); strip(ours, "ours.jpg");
  const width = 270 * (reference.still && ours.still ? 1 : columns);
  const fit = `scale=${width}:480:force_original_aspect_ratio=decrease,pad=${width}:480:0:0:color=0x202020`;
  const stacked = run(["-v", "error", "-y", "-i", join(folder, "reference.jpg"), "-i", join(folder, "ours.jpg"), "-filter_complex", `[0]${fit}[a];[1]${fit}[b];[a][b]vstack`, "-q:v", "3", join(folder, "pair.jpg")]);
  if (stacked.status !== 0) fail(`Could not write pair.jpg: ${String(stacked.stderr).trim().split("\n").at(-1)}`);
}

function compare() {
  const referenceFile = flag("reference"), oursFile = flag("ours");
  if (!referenceFile || !oursFile) fail("compare needs --reference <file> and --ours <file>.");
  for (const file of [referenceFile, oursFile]) if (!existsSync(file)) fail(`${file} does not exist.`);
  const round = Number(flag("round", (rounds().at(-1) ?? 0) + 1)), columns = Number(flag("columns", 8));
  const folder = join(DIR, `r${round}`);
  mkdirSync(folder, { recursive: true });
  const reference = measure(resolve(referenceFile), folder, "reference"), ours = measure(resolve(oursFile), folder, "ours");
  // A jump cut inside one framing scores too low to detect. Cuts you can see on the pair sheet replace the detected ones.
  const seen = (name) => (flag(name) === null ? null : flag(name) === "none" ? [] : flag(name).split(",").filter(Boolean).map(Number));
  if (seen("reference-cuts")) reference.cuts = seen("reference-cuts");
  if (seen("our-cuts")) ours.cuts = seen("our-cuts");
  pairSheet(reference, ours, folder, columns);
  const measured = measuredScores(reference, ours);
  writeFileSync(join(folder, "measures.json"), JSON.stringify({ version: 1, round, reference, ours, measured }, null, 2));
  const rubricFile = join(folder, "rubric.json");
  if (!existsSync(rubricFile)) {
    writeFileSync(rubricFile, JSON.stringify({ version: 1, round, changed: "", scores: Object.fromEntries(RUBRIC.filter((line) => line.still || !(reference.still && ours.still)).map(({ id, ask }) => [id, { score: null, note: "", ask }])) }, null, 2));
  }
  console.log(`Round ${round}: wrote match/r${round}/pair.jpg, measures.json and rubric.json.`);
  for (const [id, item] of Object.entries(measured)) console.log(`  ${id}: ${item.score === null ? "not measured" : item.score.toFixed(2)}  ${item.note}`);
  console.log(`Open pair.jpg, score each line of rubric.json from 0 to 3, write what differs in "note" and what this round changed in "changed", then run: node scripts/match.mjs score --round ${round}`);
}

function score() {
  const round = Number(flag("round", rounds().at(-1)));
  const folder = join(DIR, `r${round}`);
  if (!existsSync(join(folder, "rubric.json"))) fail(`No match/r${round}/rubric.json. Run compare first.`);
  const rubric = JSON.parse(readFileSync(join(folder, "rubric.json"), "utf8")), { measured, reference, ours } = JSON.parse(readFileSync(join(folder, "measures.json"), "utf8"));
  // A still round is scored on fewer lines than a clip round, so a round is only ever compared with one of its own kind.
  const kind = reference.still && ours.still ? "still" : "clip";
  const lines = RUBRIC.filter(({ id }) => rubric.scores?.[id]);
  if (!lines.length) fail(`match/r${round}/rubric.json has no lines to score. Delete it and run compare again.`);
  const missing = lines.filter(({ id }) => !Number.isInteger(rubric.scores?.[id]?.score) || rubric.scores[id].score < 0 || rubric.scores[id].score > 3).map(({ id }) => id);
  if (missing.length) fail(`rubric.json needs a whole score from 0 to 3 for: ${missing.join(", ")}. Use 3 only when you cannot tell the two apart on that line.`);
  const unexplained = lines.filter(({ id }) => rubric.scores[id].score < 3 && !String(rubric.scores[id].note).trim()).map(({ id }) => id);
  if (unexplained.length) fail(`Every score below 3 needs a note saying what differs: ${unexplained.join(", ")}.`);
  const result = total(rubric.scores, measured), gaps = weakest(rubric.scores, measured);
  const ledgerFile = join(DIR, "ledger.json");
  const ledger = existsSync(ledgerFile) ? JSON.parse(readFileSync(ledgerFile, "utf8")) : { version: 1, rounds: [] };
  const previous = ledger.rounds.filter((entry) => entry.round < round && (entry.kind ?? "clip") === kind).at(-1);
  ledger.rounds = [...ledger.rounds.filter((entry) => entry.round !== round), { round, kind, score: result.score, looked: result.looked, measured: result.measured, changed: rubric.changed ?? "", fixNext: gaps.slice(0, 3) }].sort((a, b) => a.round - b.round);
  writeFileSync(ledgerFile, JSON.stringify(ledger, null, 2));
  console.log(`Round ${round} (${kind}): ${result.score}/100 (looked ${result.looked}/100, measured ${result.measured ?? "n/a"}/100)${previous ? `, ${result.score >= previous.score ? "+" : ""}${result.score - previous.score} on round ${previous.round}` : ""}.`);
  if (previous && result.score < previous.score) console.log(`This round is worse than round ${previous.round}. Go back to that round's inputs and change something else.`);
  console.log("Fix next, largest gap first:");
  for (const gap of gaps.slice(0, 3)) console.log(`  ${gap.id} (${gap.score}): ${gap.note}`);
}

/** One labelled tile per option in a single image. A video contributes its frame at --at seconds. */
function sheet() {
  const out = process.argv[3];
  const options = process.argv.slice(4).filter((arg, i, all) => !arg.startsWith("--") && !all[i - 1]?.startsWith("--")).map((arg) => {
    const cut = arg.indexOf("=");
    if (cut < 1) fail(`sheet takes "<label>=<file>" for each option; got ${arg}`);
    return { label: arg.slice(0, cut), file: arg.slice(cut + 1) };
  });
  if (!out || !/\.jpe?g$/i.test(out) || options.length < 2) fail('Usage: node scripts/match.mjs sheet <out.jpg> "<label>=<file>" "<label>=<file>" ... [--at 1]');
  if (options.length > 8) fail("A sheet holds at most 8 options. Make two sheets.");
  for (const { file } of options) if (!existsSync(file)) fail(`${file} does not exist.`);
  mkdirSync(dirname(resolve(out)), { recursive: true });
  const at = flag("at", "1"), font = labelFont(flag("font"));
  if (!font) fail("No label font found. Pass --font <file.ttf>.");
  const inputs = options.flatMap(({ file }) => (isImage(file) ? ["-i", file] : ["-ss", at, "-i", file]));
  const escape = (text) => text.replace(/\\/g, "\\\\").replace(/'/g, "\u2019").replace(/:/g, "\\:").replace(/%/g, "\\%");
  const tiles = options.map(({ label }, i) => `[${i}:v]scale=360:640:force_original_aspect_ratio=decrease,pad=360:640:(ow-iw)/2:(oh-ih)/2:color=0x202020,drawtext=fontfile='${font.replace(/:/g, "\\:")}':text='${escape(label)}':fontsize=24:fontcolor=white:box=1:boxcolor=black@0.75:boxborderw=6:x=8:y=8[t${i}]`);
  const graph = `${tiles.join(";")};${options.map((_, i) => `[t${i}]`).join("")}hstack=inputs=${options.length}`;
  const result = run(["-v", "error", "-y", ...inputs, "-filter_complex", graph, "-frames:v", "1", "-q:v", "3", out]);
  if (result.status !== 0) fail(`Could not write ${out}: ${String(result.stderr).trim().split("\n").at(-1)}`);
  console.log(`Wrote ${out} with ${options.length} options: ${options.map(({ label }) => label).join(", ")}.`);
}

const command = process.argv[2];
if (command === "compare") compare();
else if (command === "score") score();
else if (command === "sheet") sheet();
else if (command === "ledger") {
  const file = join(DIR, "ledger.json");
  if (!existsSync(file)) fail("No rounds scored yet.");
  for (const entry of JSON.parse(readFileSync(file, "utf8")).rounds) console.log(`r${entry.round}  ${entry.kind ?? "clip"}  ${entry.score}/100  ${entry.changed}`);
} else fail("Usage: node scripts/match.mjs compare --reference <file> --ours <file> [--round <n>] | score [--round <n>] | ledger | sheet <out.jpg> <label>=<file> ...");
