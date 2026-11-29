import { existsSync, mkdirSync, writeFileSync, readFileSync } from "node:fs";
import { join, basename } from "node:path";
import { ensure, safeId, atomicJson, saveProject, digest, invalidate } from "./ugc-state.mjs";
import { clampWords, phraseRanges } from "../core/words.js";

// Fields the style layer reads from a shot: the glass side, a fixed zoom and the transition into the shot.
// `speech` replaces the shot's own sound with a file in media/narration/, starting on the shot's first frame.
const STYLE_SHOT_FIELDS = ["overlays", "zoom", "transition", "speech"];
// The untouched ugc starter, in any kit version: no shots, headlines, narration or music yet.
const isStarter = (text) => /shots:\[\],headlines:\[\],narration:\[\],music:null,?\}\);$/.test(text.replace(/\/\/.*$/gm, "").replace(/\s+/g, ""));

// Transcribers return words with no length and words that start before the last one ended. Both are repaired in
// order (0.04 s minimum, start no earlier than the previous end); only a word with no text or no time is refused.
export function normalizeWords(value) {
  const words = value?.words ?? value?.result?.words;
  ensure(Array.isArray(words) && words.length > 0 && words.length <= 20000, "CAPTION_WORDS", "Supply a non-empty words array, at most 20,000 entries.");
  return clampWords(words.filter((entry) => entry.type !== "spacing" && entry.type !== "audio_event").map((entry) => {
    const word = entry.word ?? entry.text, start = Number(entry.start), end = Number(entry.end);
    ensure(typeof word === "string" && word.trim() && Number.isFinite(start) && Number.isFinite(end) && start >= 0,
      "CAPTION_WORD", "Every caption word needs text and finite start/end seconds.");
    return { word, start, end };
  })).map(({ word, start, end }) => ({ word, start: +start.toFixed(4), end: +end.toFixed(4) }));
}
export function saveCaptions(root, project, value, options = {}) {
  const shot = options.shot ? safeId(options.shot) : null, assetId = options.asset ? safeId(options.asset) : null;
  ensure(!shot || !value.clock || value.clock === "source", "CAPTION_CLOCK", "Shot captions require original source-clock timing, not prepared or output audio timing.");
  // An asset without a shot is a narration track: its times run from the start of that audio file.
  const assetOnly = Boolean(assetId && !shot);
  ensure(!assetOnly || !value.clock || value.clock === "source", "CAPTION_CLOCK", "Asset word timings are measured from the start of that audio. Omit --asset to import output-clock captions.");
  const words = normalizeWords(value);
  // Hand-written caption breaks ride along with the words and must cover every one of them.
  let phrases = null;
  if (value.phrases != null) {
    try { phrases = phraseRanges(words, value.phrases); } catch (error) { ensure(false, "CAPTION_PHRASES", error.message); }
  }
  // A shot whose speech was replaced is captioned from the replacement, which is timed from the shot's first frame.
  const speech = shot ? project.shotPlan?.shots.find((item) => item.id === shot)?.speech : null;
  ensure(!speech || value.clock !== "source", "CAPTION_CLOCK", "This shot's speech is replaced: import the replacement track's word timings, not the original clip's.");
  const group = { shot, ...(speech ? { clock: "shot" } : {}), words, ...(phrases ? { phrases } : {}) };
  if (assetId) {
    const asset = project.assets[assetId];
    ensure(asset, "ASSET_MISSING", "The caption asset is not in this project.");
    const duration = asset.probe?.audioDuration ?? asset.probe?.duration;
    ensure(!duration || words.at(-1).end <= duration + 0.05, "CAPTION_DURATION", "Caption timing exceeds the measured audio duration.");
  }
  if (shot && project.shotPlan) ensure(project.shotPlan.shots.some((item) => item.id === shot), "SHOT_MISSING", "The caption shot is not in the current shot plan.");
  mkdirSync(join(root, "media", "words"), { recursive: true });
  if (assetOnly) {
    // Filed under the stored audio's name (<asset id>-<hash>), which narration entries and speech.mjs use. Its
    // placement comes from the shot plan's narration, so it adds no visible caption group on the output clock.
    const name = basename(project.assets[assetId].path).replace(/\.[a-z0-9]+$/i, "");
    atomicJson(join(root, "media", "words", `${name}.json`), { clock: "source", words });
    project.revision += 1;
    saveProject(root, project, "narration_words_updated", { assetId, file: `${name}.json`, words: words.length });
    return { file: `media/words/${name}.json`, words: words.length };
  }
  const file = join(root, "ugc", "captions.json");
  const existing = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : [];
  const groups = [...existing.filter((item) => item.shot !== shot), group];
  mkdirSync(join(root, "edit"), { recursive: true });
  // Word timings are filed where speech.mjs looks: under the shot for its own sound, under the track for a replacement.
  atomicJson(join(root, "media", "words", `${speech ? speech.replace(/\.[a-z0-9]+$/i, "") : shot ?? "captions"}.json`), speech ? { words } : { clock: shot ? "source" : "output", words });
  atomicJson(file, groups);
  writeFileSync(join(root, "edit", "captions.js"), `// Generated by ugc captions. Times are source-clock when shot is set, output-clock otherwise.\nexport const CAPTIONS = ${JSON.stringify(groups, null, 2)};\n`);
  project.captions = { groups: groups.length, words: groups.reduce((sum, group) => sum + group.words.length, 0), sha256: digest(JSON.stringify(groups)) };
  project.revision += 1;
  saveProject(root, project, "captions_updated", { shot, assetId, ...project.captions });
  return project.captions;
}
export function removeCaptions(root, project, options) {
  const shot = options.shot === "global" ? null : safeId(options.shot);
  const file = join(root, "ugc", "captions.json");
  const groups = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")).filter((group) => group.shot !== shot) : [];
  writeCaptionGroups(root, project, groups, "captions_removed", { shot });
}
function writeCaptionGroups(root, project, groups, event, details) {
  atomicJson(join(root, "ugc", "captions.json"), groups);
  mkdirSync(join(root, "edit"), { recursive: true });
  writeFileSync(join(root, "edit", "captions.js"), `export const CAPTIONS = ${JSON.stringify(groups, null, 2)};\n`);
  project.captions = { groups: groups.length, words: groups.reduce((sum, group) => sum + group.words.length, 0), sha256: digest(JSON.stringify(groups)) };
  saveProject(root, project, event, details);
}
export function compileShots(root, project, plan) {
  const timelineFile = join(root, "edit", "timeline.js");
  if (existsSync(timelineFile)) {
    const current = readFileSync(timelineFile, "utf8");
    ensure(project.timelineSha256 ? digest(current) === project.timelineSha256 : isStarter(current),
      "TIMELINE_MANUAL_EDITS", "Timeline has unmanaged edits. Preserve it and move its soundtrack, mute and end-card settings into the canonical shot plan before recompiling.");
  }
  ensure(Object.keys(plan).every((key) => ["width", "height", "fps", "shots", "headlines", "narration", "music"].includes(key)), "SHOT_PLAN_FIELDS", "The canonical plan supports width, height, fps, shots, headlines, narration and music. Other fields cannot be silently discarded.");
  const width = plan.width ?? project.shotPlan?.width ?? 1080, height = plan.height ?? project.shotPlan?.height ?? 1920, fps = plan.fps ?? project.shotPlan?.fps ?? 30;
  ensure(Number.isInteger(width) && Number.isInteger(height) && width > 0 && height > 0 && width <= 3840 && height <= 3840 && width % 2 === 0 && height % 2 === 0,
    "CANVAS", "Canvas dimensions must be positive even integers, no larger than 3840.");
  ensure(Number.isFinite(fps) && fps > 0 && fps <= 60, "FRAME_RATE", "Frame rate must be greater than 0 and at most 60.");
  ensure(Array.isArray(plan.shots) && plan.shots.length > 0 && plan.shots.length <= 1000, "SHOTS", "Supply 1–1000 shots.");
  const ids = new Set();
  const priorShots = new Map((project.shotPlan?.shots ?? []).map((shot) => [shot.id, shot]));
  const canonicalShots = plan.shots.map((shot) => ({ ...priorShots.get(shot.id), ...shot }));
  const shots = canonicalShots.map((shot) => {
    safeId(shot.id);
    ensure(Object.keys(shot).every((key) => ["id", "assetId", "kind", "len", "from", "to", "keep", "corner", "mute", ...STYLE_SHOT_FIELDS].includes(key)), "SHOT_FIELDS", "Unsupported shot fields would be discarded. Keep this timeline manual or express it with supported fields.");
    ensure(!shot.kind || ["clip", "end"].includes(shot.kind), "SHOT_KIND", "The shot plan supports clip and end shots. Preserve other timeline types manually.");
    ensure(shot.mute === undefined || typeof shot.mute === "boolean", "SHOT_MUTE", "Shot mute must be a boolean.");
    ensure(shot.overlays == null || ["left", "right"].includes(shot.overlays), "SHOT_OVERLAYS", "Shot overlays is left, right or null.");
    ensure(shot.zoom === undefined || (Number.isFinite(shot.zoom) && shot.zoom >= 1 && shot.zoom <= 2), "SHOT_ZOOM", "Shot zoom is a scale from 1 to 2.");
    ensure(shot.transition === undefined || (["cut", "flash", "fade"].includes(shot.transition?.kind) && (shot.transition.seconds === undefined || (Number.isFinite(shot.transition.seconds) && shot.transition.seconds > 0 && shot.transition.seconds <= 3))),
      "SHOT_TRANSITION", "Shot transition is { kind: cut|flash|fade, seconds? } for the cut into the shot.");
    ensure(shot.speech === undefined || (typeof shot.speech === "string" && /^[a-zA-Z0-9_-]+(\.(wav|mp3|m4a|aac|flac))?$/.test(shot.speech) && (shot.kind ?? "clip") === "clip"),
      "SHOT_SPEECH", "Shot speech is the name of an audio file in media/narration/ (wav, mp3, m4a, aac or flac) on a clip shot.");
    const styled = Object.fromEntries(STYLE_SHOT_FIELDS.filter((key) => shot[key] !== undefined).map((key) => [key, shot[key]]));
    if (shot.kind === "end" && !shot.assetId) {
      ensure(Number.isFinite(shot.len) && shot.len > 0, "SHOT_DURATION", "An end card needs a positive length.");
      ensure(!ids.has(shot.id), "SHOT_ID", "Every shot needs a unique ID."); ids.add(shot.id);
      return { id: shot.id, kind: "end", len: shot.len, ...styled };
    }
    safeId(shot.assetId);
    ensure(!ids.has(shot.id), "SHOT_ID", "Every shot needs a unique ID."); ids.add(shot.id);
    const asset = project.assets[shot.assetId];
    ensure(asset?.mime.startsWith("video/") && asset.probe?.verification === "probed", "SHOT_ASSET", "Shot assets must be imported videos verified by ffprobe. Set FFPROBE and ingest again if needed.");
    const actual = asset.probe.videoDuration ?? asset.probe.duration;
    ensure(Number.isFinite(actual) && actual > 0, "SHOT_DURATION", "The video has no measured duration.");
    const keep = shot.keep ?? [[shot.from ?? 0, shot.to ?? Math.floor(actual * fps) / fps]];
    ensure(Array.isArray(keep) && keep.length > 0, "SHOT_KEEP", "A shot needs at least one keep range.");
    let end = 0;
    for (const range of keep) {
      ensure(Array.isArray(range) && range.length === 2 && range.every(Number.isFinite) && range[0] >= end && range[1] > range[0] && range[1] <= actual + 0.001,
        "SHOT_KEEP", "Keep ranges must be ordered, non-overlapping and within the probed video duration.");
      end = range[1];
    }
    return { id: shot.id, kind: shot.kind ?? "clip", file: basename(asset.path), keep, ...(shot.kind === "end" ? { to: keep.at(-1)[1] } : {}), corner: shot.corner ?? "right", mute: Boolean(shot.mute || shot.speech), ...styled };
  });
  const normalized = { width, height, fps, shots: canonicalShots, headlines: plan.headlines ?? project.shotPlan?.headlines ?? [],
    narration: plan.narration ?? project.shotPlan?.narration ?? [], music: Object.hasOwn(plan, "music") ? plan.music : project.shotPlan?.music ?? null };
  ensure(Array.isArray(normalized.headlines) && normalized.headlines.every((line) => Array.isArray(line) && ids.has(line[0])), "HEADLINES", "Every headline must refer to a retained shot.");
  // The tuple core/timeline.js reads: [shot, start, end, side, "line one|line two", { hook, logo }?].
  const headlineOptions = (options) => options === undefined || (options !== null && typeof options === "object" && !Array.isArray(options)
    && (options.hook === undefined || typeof options.hook === "boolean")
    && (options.logo == null || typeof options.logo === "string" && options.logo.length > 0));
  ensure(normalized.headlines.every(([, start, end, side, text, options, ...rest]) => rest.length === 0 && Number.isFinite(start) && Number.isFinite(end) && end > start
    && ["left", "right", "center", "top"].includes(side) && typeof text === "string" && text.trim().length > 0 && headlineOptions(options)),
  "HEADLINES", "Headlines are [shotId, start, end, left|right|center|top, \"line one|line two\", { hook?, logo? }?] with finite start before end.");
  ensure(Array.isArray(normalized.narration) && normalized.narration.every((line) => Array.isArray(line) && line.length === 3 && ids.has(line[0]) && Number.isFinite(line[1]) && line[1] >= 0 && typeof line[2] === "string" && /^[a-zA-Z0-9_-]+$/.test(line[2])), "NARRATION", "Narration uses [shotId, sourceStartSeconds, audioBasename] entries.");
  ensure(!normalized.music || typeof normalized.music.file === "string" && !normalized.music.file.includes("..") && !normalized.music.file.startsWith("/") && [normalized.music.at ?? 0, normalized.music.from ?? 0].every((time) => Number.isFinite(time) && time >= 0), "MUSIC", "Music needs a relative media file and nonnegative at/from seconds.");
  const hash = digest(JSON.stringify(normalized));
  mkdirSync(join(root, "edit"), { recursive: true });
  atomicJson(join(root, "ugc", "shots.json"), normalized);
  const exports = "WIDTH, HEIGHT, FPS, FRAMES, TOTAL, LAYOUT, FORMAT, SHOTS, SHOT, HEADLINES, NARRATION, MUSIC, CUTS, place, kept, shotAt";
  const config = { canvas: { width, height }, fps, layout: "reel", format: "ugc", shots, headlines: normalized.headlines, narration: normalized.narration, music: normalized.music };
  writeFileSync(join(root, "edit", "timeline.js"), `// Generated from ugc/shots.json and probed media facts.\nimport { build } from "../core/timeline.js";\nexport const { ${exports} } = build(${JSON.stringify(config, null, 2)});\n`);
  if (!existsSync(join(root, "edit", "scenes.js"))) writeFileSync(join(root, "edit", "scenes.js"), "export const SCENES = [];\n");
  project.timelineSha256 = digest(readFileSync(timelineFile));
  const captionFile = join(root, "ugc", "captions.json");
  if (existsSync(captionFile)) {
    const groups = JSON.parse(readFileSync(captionFile, "utf8")), removed = groups.filter((group) => group.shot !== null && !ids.has(group.shot));
    if (removed.length) writeCaptionGroups(root, project, groups.filter((group) => group.shot === null || ids.has(group.shot)), "captions_pruned", { removedShots: removed.map((group) => group.shot) });
  }
  project.shotPlan = { ...normalized, sha256: hash };
  project.revision += 1;
  saveProject(root, project, "shots_compiled", { sha256: hash, shots: shots.length, width, height, fps });
  return project.shotPlan;
}
