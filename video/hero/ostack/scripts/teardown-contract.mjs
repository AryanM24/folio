// Checks reference.json and style.json against the video skills contract. Pure: no files, no ffmpeg, no exit.
// Every function returns a list of messages that start with the field path, so the fix is obvious from the error.
// Unknown fields are never an error and are never removed. Style sections may be null or absent.
export const ENUMS = {
  platform: ["tiktok", "instagram", "youtube", "x", "pinterest", "file"],
  hookKind: ["claim", "question", "demonstration", "stunt", "story", "other"],
  role: ["hook", "problem", "proof", "demo", "payoff", "cta", "other"],
  shot: ["presenter", "screen", "product", "broll", "graphic", "text"],
  audio: ["speech", "music", "sfx", "silence"],
  case: ["upper", "lower", "sentence", "asis"],
  active: ["none", "color", "underline", "scale", "box", "fill"],
  enter: ["none", "pop", "fade", "slide"],
  cutOn: ["word", "beat", "free"],
  punchOn: ["emphasis", "cut", "none"],
  transition: ["cut", "flash", "whip", "zoom", "fade"],
  overlay: ["header", "sticker", "progress", "card", "image"],
  broll: ["full", "inset"],
  region: ["top-left", "top", "top-right", "left", "center", "right", "bottom-left", "bottom", "bottom-right"],
};
export const MIN_WORD_SECONDS = 0.04;
const JOIN = 0.001;

const isObject = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
const isNumber = (v) => typeof v === "number" && Number.isFinite(v);
const isText = (v) => typeof v === "string" && v.trim().length > 0;
const HEX = /^#[0-9a-f]{6}([0-9a-f]{2})?$/i;
const f2 = (n) => Number(n).toFixed(2);

// A small checker: each method records "<path>: <problem>" and returns whether the value passed.
function checker() {
  const errors = [];
  const bad = (path, problem) => { errors.push(`${path}: ${problem}`); return false; };
  const c = {
    errors, bad,
    object: (v, path) => isObject(v) || bad(path, "must be an object"),
    text: (v, path) => isText(v) || bad(path, "must be a non-empty string"),
    textOrNull: (v, path) => v === null || typeof v === "string" || bad(path, "must be a string or null"),
    number: (v, path, { min = -Infinity, max = Infinity, integer = false } = {}) => {
      if (!isNumber(v)) return bad(path, "must be a number");
      if (integer && !Number.isInteger(v)) return bad(path, "must be a whole number");
      if (v < min) return bad(path, `must be at least ${min}, got ${v}`);
      return v <= max || bad(path, `must be at most ${max}, got ${v}`);
    },
    numberOrNull: (v, path, range) => v === null || c.number(v, path, range),
    bool: (v, path) => typeof v === "boolean" || bad(path, "must be true or false"),
    oneOf: (v, path, list) => list.includes(v) || bad(path, `must be one of ${list.join(", ")}; got ${JSON.stringify(v)}`),
    hex: (v, path) => (typeof v === "string" && HEX.test(v)) || bad(path, `must be a hex colour such as "#ffffff"; got ${JSON.stringify(v)}`),
    // Runs `check` only when an optional value is present; null and absent both mean "house default".
    present: (v, check) => { if (v !== undefined && v !== null) check(v); },
  };
  return c;
}

/** Beats must start at 0, join end to start and finish at the video's length. `seconds` null skips the last check. */
export function beatCoverage(beats, seconds, fps = 30) {
  const errors = [];
  if (!Array.isArray(beats) || !beats.length) return ["beats: must list at least one beat"];
  const tolerance = Math.max(0.05, 1.5 / (fps || 30));
  beats.forEach((beat, i) => {
    const at = `beats[${i}]`;
    if (!isObject(beat) || !isNumber(beat.start) || !isNumber(beat.end)) { errors.push(`${at}: start and end must be numbers`); return; }
    if (beat.end <= beat.start) errors.push(`${at}.end: must be after start (${beat.start}), got ${beat.end}`);
    const previous = i ? beats[i - 1].end : 0;
    if (!isNumber(previous)) return;
    const diff = beat.start - previous;
    if (diff > JOIN) errors.push(`${at}.start: gap of ${f2(diff)}s; ${i ? `beats[${i - 1}] ends at ${previous}` : "the first beat must start at 0"} and this one starts at ${beat.start}`);
    if (diff < -JOIN) errors.push(`${at}.start: overlaps beats[${i - 1}] by ${f2(-diff)}s; it ends at ${previous} and this one starts at ${beat.start}`);
  });
  const last = beats.at(-1)?.end;
  if (isNumber(seconds) && isNumber(last) && Math.abs(last - seconds) > tolerance) {
    errors.push(`beats[${beats.length - 1}].end: the last beat must end at the video's length ${seconds}, got ${last}`);
  }
  return errors;
}

function checkWords(c, words, seconds) {
  if (!Array.isArray(words)) return c.bad("transcript.words", "must be a list");
  let previousEnd = 0;
  words.forEach((word, i) => {
    const at = `transcript.words[${i}]`;
    if (!c.object(word, at)) return;
    c.text(word.word, `${at}.word`);
    if (!c.number(word.start, `${at}.start`, { min: 0 }) || !c.number(word.end, `${at}.end`)) return;
    if (word.end <= word.start) c.bad(`${at}.end`, `must be after start (${word.start}), got ${word.end}`);
    if (word.start < previousEnd - 1e-9) c.bad(`${at}.start`, `overlaps the previous word, which ends at ${previousEnd}; got ${word.start}`);
    if (isNumber(seconds) && word.end > seconds + 0.5) c.bad(`${at}.end`, `is past the video's length ${seconds}, got ${word.end}`);
    previousEnd = word.end;
  });
}

// One piece of text on screen: a plain string (older files), or { text, from, to, position, style }.
// Times are source seconds and may run past the beat, because a header can stay up across several beats.
function checkOnScreen(c, list, at, within) {
  if (!Array.isArray(list)) return c.bad(at, "must be a list of { text, from, to, position } items or strings; use [] when there is no text on screen");
  list.forEach((item, i) => {
    const path = `${at}[${i}]`;
    if (typeof item === "string") return;
    if (!isObject(item)) return c.bad(path, "must be { text, from, to, position } or a string");
    c.text(item.text, `${path}.text`);
    const from = item.from ?? null, to = item.to ?? null;
    const timed = c.numberOrNull(from, `${path}.from`, { min: 0 }) & c.numberOrNull(to, `${path}.to`, { min: 0 });
    if (timed && from !== null && to !== null && to <= from) c.bad(`${path}.to`, `must be after from (${from}), got ${to}`);
    within(from, `${path}.from`);
    within(to, `${path}.to`);
    c.present(item.position, (position) => {
      if (typeof position === "string") c.oneOf(position, `${path}.position`, ENUMS.region);
      else if (isObject(position)) checkPosition(c, position, `${path}.position`);
      else c.bad(`${path}.position`, `must be one of ${ENUMS.region.join(", ")}, or { "x", "y" } as fractions of the frame`);
    });
    c.present(item.style, (style) => isText(style) || isObject(style) || c.bad(`${path}.style`, "must be a string or an object"));
  });
}

/** Ids of beats holding on-screen text with no `from` or no `to`. `check` prints them; they are not errors. */
export function untimedText(beats) {
  const timed = (item) => isObject(item) && isNumber(item.from) && isNumber(item.to);
  return (Array.isArray(beats) ? beats : []).filter((beat) => isObject(beat) && Array.isArray(beat.onScreen) && beat.onScreen.some((item) => !timed(item))).map((beat) => beat.id);
}

const r2 = (n) => Math.round(n * 100) / 100;
const finite = (v) => (isNumber(v) ? v : null);
/**
 * The `measured` block of reference.json, built from what the script steps stored in teardown.json and from the
 * word timings. Each step adds its own fields, so a step that did not run leaves its fields out.
 */
export function measuredBlock(state, words) {
  const block = {};
  const shots = state?.shots, audio = state?.audio;
  if (isObject(shots)) Object.assign(block, {
    cutThreshold: shots.threshold, cuts: shots.cuts.map(({ time, score }) => ({ time, score })),
    shots: shots.shots.map(({ start, end, seconds }) => ({ start, end, seconds })),
    meanShotSeconds: shots.meanShotSeconds, medianShotSeconds: shots.medianShotSeconds,
  });
  // The audio step stores null when the file has no audio stream.
  if (audio === null) block.hasAudio = false;
  if (isObject(audio)) Object.assign(block, {
    hasAudio: true, lufs: finite(audio.lufs), truePeak: finite(audio.truePeak), meanDb: finite(audio.meanDb),
    silenceBelowDb: audio.noiseDb, silences: audio.silences.map(({ start, end, seconds }) => ({ start, end, seconds })), silentShare: audio.silentShare,
  });
  if (Array.isArray(words) && words.length) {
    const start = words[0].start, end = words.at(-1).end;
    Object.assign(block, { speechStart: start, speechEnd: end, wordCount: words.length, wordsPerSecond: words.length > 1 && end > start ? r2(words.length / (end - start)) : null });
  }
  return Object.keys(block).length ? block : null;
}

// Every field is optional, so a reference written before the block existed, or with a step skipped, still passes.
function checkMeasured(c, measured, within) {
  if (!c.object(measured, "measured")) return;
  const has = (key, check) => c.present(measured[key], (v) => check(v, `measured.${key}`));
  const spans = (key) => has(key, (list, path) => {
    if (!Array.isArray(list)) return c.bad(path, "must be a list");
    list.forEach((span, i) => {
      if (!c.object(span, `${path}[${i}]`)) return;
      const ok = c.number(span.start, `${path}[${i}].start`, { min: 0 }) & c.number(span.end, `${path}[${i}].end`);
      if (ok && span.end <= span.start) c.bad(`${path}[${i}].end`, `must be after start (${span.start}), got ${span.end}`);
      within(span.end, `${path}[${i}].end`);
    });
  });
  has("cuts", (cuts, path) => {
    if (!Array.isArray(cuts)) return c.bad(path, "must be a list; use [] for one continuous take");
    cuts.forEach((cut, i) => {
      if (!c.object(cut, `${path}[${i}]`)) return;
      if (c.number(cut.time, `${path}[${i}].time`, { min: 0 }) && i && isNumber(cuts[i - 1]?.time) && cut.time <= cuts[i - 1].time) c.bad(`${path}[${i}].time`, `must be after the cut before it (${cuts[i - 1].time}), got ${cut.time}`);
      within(cut.time, `${path}[${i}].time`);
      c.present(cut.score, (v) => c.number(v, `${path}[${i}].score`, { min: 0, max: 1 }));
    });
  });
  spans("shots");
  spans("silences");
  for (const key of ["meanShotSeconds", "medianShotSeconds"]) has(key, (v, path) => c.number(v, path, { min: 0.001 }));
  has("cutThreshold", (v, path) => c.number(v, path, { min: 0, max: 1 }));
  has("hasAudio", c.bool);
  for (const key of ["lufs", "truePeak", "meanDb", "silenceBelowDb"]) has(key, c.number);
  has("silentShare", (v, path) => c.number(v, path, { min: 0, max: 1 }));
  for (const key of ["speechStart", "speechEnd", "wordsPerSecond"]) has(key, (v, path) => c.number(v, path, { min: 0 }));
  has("wordCount", (v, path) => c.number(v, path, { min: 0, integer: true }));
}

/** Problems in a reference.json, or an empty list. */
export function validateReference(ref) {
  const c = checker();
  if (!c.object(ref, "reference")) return c.errors;
  if (ref.version !== 1) c.bad("version", "must be 1");
  if (!isText(ref.id) || !/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(ref.id)) c.bad("id", "must use only letters, digits, dot, dash and underscore");
  const source = ref.source, downloaded = isObject(source) && source.file !== null;
  if (c.object(source, "source")) {
    c.oneOf(source.platform, "source.platform", ENUMS.platform);
    if (source.platform === "file") c.textOrNull(source.url ?? null, "source.url");
    else c.text(source.url, "source.url");
    c.textOrNull(source.author ?? null, "source.author");
    if (source.postedAt != null && !/^\d{4}-\d{2}-\d{2}/.test(String(source.postedAt))) c.bad("source.postedAt", "must be a date such as 2026-10-30, or null");
    if (!isText(source.capturedAt) || Number.isNaN(Date.parse(source.capturedAt))) c.bad("source.capturedAt", "must be an ISO time such as 2026-11-14T01:00:00Z");
    if (source.file !== null) c.text(source.file, "source.file");
    if (source.sha256 !== null && !/^[0-9a-f]{64}$/.test(String(source.sha256))) c.bad("source.sha256", "must be 64 lowercase hex characters, or null");
    if ((source.file === null) !== (source.sha256 === null)) c.bad("source.sha256", "file and sha256 are set together or are both null");
  }
  if (c.object(ref.metrics, "metrics")) {
    for (const key of ["views", "likes", "comments", "shares", "saves"]) {
      if (ref.metrics[key] === undefined) c.bad(`metrics.${key}`, "is missing; use null when the platform did not return it");
      else c.numberOrNull(ref.metrics[key], `metrics.${key}`, { min: 0 });
    }
  }
  const media = ref.media, seconds = isObject(media) && isNumber(media.seconds) ? media.seconds : null;
  if (c.object(media, "media")) {
    // Without a downloaded file these are only known if the platform reported them.
    const size = (v, path, range) => (downloaded ? c.number(v, path, range) : c.numberOrNull(v ?? null, path, range));
    size(media.seconds, "media.seconds", { min: 0.1 });
    size(media.width, "media.width", { min: 1, integer: true });
    size(media.height, "media.height", { min: 1, integer: true });
    size(media.fps, "media.fps", { min: 1 });
    c.bool(media.hasSpeech, "media.hasSpeech");
    c.textOrNull(media.language ?? null, "media.language");
  }
  if (c.object(ref.transcript, "transcript")) {
    if (typeof ref.transcript.text !== "string") c.bad("transcript.text", "must be a string; use \"\" when nothing is spoken");
    checkWords(c, ref.transcript.words, seconds);
    if (media?.hasSpeech === false && ref.transcript.words?.length) c.bad("media.hasSpeech", "is false but transcript.words is not empty");
  }
  const within = (v, path) => { if (isNumber(seconds) && isNumber(v) && v > seconds + 0.05) c.bad(path, `is past the video's length ${seconds}, got ${v}`); };
  if (c.object(ref.hook, "hook")) {
    const ok = c.number(ref.hook.start, "hook.start", { min: 0 }) && c.number(ref.hook.end, "hook.end");
    if (ok && ref.hook.end <= ref.hook.start) c.bad("hook.end", `must be after start (${ref.hook.start}), got ${ref.hook.end}`);
    within(ref.hook.end, "hook.end");
    c.textOrNull(ref.hook.spoken ?? null, "hook.spoken");
    c.textOrNull(ref.hook.onScreen ?? null, "hook.onScreen");
    c.oneOf(ref.hook.kind, "hook.kind", ENUMS.hookKind);
  }
  c.errors.push(...beatCoverage(ref.beats, seconds, media?.fps));
  const ids = new Set();
  for (const [i, beat] of (Array.isArray(ref.beats) ? ref.beats : []).entries()) {
    const at = `beats[${i}]`;
    if (!isObject(beat)) continue;
    if (c.text(beat.id, `${at}.id`)) { if (ids.has(beat.id)) c.bad(`${at}.id`, `"${beat.id}" is used twice`); ids.add(beat.id); }
    c.oneOf(beat.role, `${at}.role`, ENUMS.role);
    c.oneOf(beat.shot, `${at}.shot`, ENUMS.shot);
    c.text(beat.camera, `${at}.camera`);
    c.text(beat.action, `${at}.action`);
    c.textOrNull(beat.spoken ?? null, `${at}.spoken`);
    checkOnScreen(c, beat.onScreen, `${at}.onScreen`, within);
    const audio = Array.isArray(beat.audio) ? beat.audio : [beat.audio];
    if (!audio.length) c.bad(`${at}.audio`, "must name at least one of speech, music, sfx, silence");
    audio.forEach((kind) => c.oneOf(kind, `${at}.audio`, ENUMS.audio));
  }
  c.text(ref.formula, "formula");
  if (c.numberOrNull(ref.productFirstSeen ?? null, "productFirstSeen", { min: 0 })) within(ref.productFirstSeen, "productFirstSeen");
  c.textOrNull(ref.style ?? null, "style");
  c.present(ref.measured, (measured) => checkMeasured(c, measured, within));
  if (!Array.isArray(ref.unseen) || ref.unseen.some((item) => !isText(item))) c.bad("unseen", "must be a list of strings; use [] when everything was inspected");
  else if (isObject(source) && source.file === null && !ref.unseen.length) c.bad("unseen", "must say what was not inspected (such as \"frames\", \"audio\") when source.file is null");
  return c.errors;
}

const checkStroke = (c, v, path) => c.present(v, (stroke) => { if (c.object(stroke, path)) { c.hex(stroke.color, `${path}.color`); c.number(stroke.width, `${path}.width`, { min: 0 }); } });
const checkPosition = (c, v, path) => c.present(v, (p) => { if (c.object(p, path)) { c.number(p.x, `${path}.x`, { min: 0, max: 1 }); c.number(p.y, `${path}.y`, { min: 0, max: 1 }); } });
function checkAnchor(c, v, path) {
  if (v === undefined) return;
  if (v === "start" || v === "end" || (isNumber(v) && v >= 0)) return;
  if (isObject(v) && Number.isInteger(v.word) && v.word >= 0) return;
  c.bad(path, 'must be "start", "end", a number of seconds, or { "word": <index> }');
}

function checkCaptions(c, captions) {
  if (!c.object(captions, "captions")) return;
  const has = (key, check) => c.present(captions[key], (v) => check(v, `captions.${key}`));
  has("enabled", c.bool);
  has("font", (font, path) => {
    if (!c.object(font, path)) return;
    c.present(font.family, (v) => c.text(v, `${path}.family`));
    c.present(font.weight, (v) => c.number(v, `${path}.weight`, { min: 100, max: 900 }));
    c.present(font.file, (v) => c.text(v, `${path}.file`));
  });
  has("size", (v, path) => c.number(v, path, { min: 1 }));
  has("case", (v, path) => c.oneOf(v, path, ENUMS.case));
  has("color", c.hex);
  checkStroke(c, captions.stroke, "captions.stroke");
  has("box", (box, path) => {
    if (!c.object(box, path)) return;
    c.hex(box.color, `${path}.color`);
    c.present(box.opacity, (v) => c.number(v, `${path}.opacity`, { min: 0, max: 1 }));
    c.present(box.radius, (v) => c.number(v, `${path}.radius`, { min: 0 }));
    c.present(box.padding, (v) => c.number(v, `${path}.padding`, { min: 0 }));
  });
  has("shadow", (shadow, path) => {
    if (!c.object(shadow, path)) return;
    // The editor's presets write shadows as rgba(), so both forms are accepted.
    if (!(typeof shadow.color === "string" && /^rgba?\(/.test(shadow.color))) c.hex(shadow.color, `${path}.color`);
    c.present(shadow.blur, (v) => c.number(v, `${path}.blur`, { min: 0 }));
    c.present(shadow.y, (v) => c.number(v, `${path}.y`));
  });
  checkPosition(c, captions.position, "captions.position");
  has("maxWords", (v, path) => c.number(v, path, { min: 1, integer: true }));
  has("maxChars", (v, path) => c.number(v, path, { min: 1, integer: true }));
  has("active", (active, path) => {
    if (!c.object(active, path)) return;
    c.oneOf(active.mode, `${path}.mode`, ENUMS.active);
    c.present(active.color, (v) => c.hex(v, `${path}.color`));
    c.present(active.scale, (v) => c.number(v, `${path}.scale`, { min: 0.1 }));
  });
  has("enter", (enter, path) => {
    if (!c.object(enter, path)) return;
    c.oneOf(enter.kind, `${path}.kind`, ENUMS.enter);
    c.present(enter.seconds, (v) => c.number(v, `${path}.seconds`, { min: 0 }));
  });
}

/** Problems in a style.json, or an empty list. */
export function validateStyle(style) {
  const c = checker();
  if (!c.object(style, "style")) return c.errors;
  if (style.version !== 1) c.bad("version", "must be 1");
  c.text(style.name, "name");
  c.present(style.canvas, (canvas) => {
    if (!c.object(canvas, "canvas")) return;
    c.number(canvas.width, "canvas.width", { min: 1, integer: true });
    c.number(canvas.height, "canvas.height", { min: 1, integer: true });
    c.number(canvas.fps, "canvas.fps", { min: 1 });
    c.present(canvas.safe, (safe) => { if (c.object(safe, "canvas.safe")) for (const side of ["top", "bottom", "left", "right"]) c.number(safe[side], `canvas.safe.${side}`, { min: 0 }); });
  });
  c.present(style.captions, (captions) => checkCaptions(c, captions));
  c.present(style.cuts, (cuts) => {
    if (!c.object(cuts, "cuts")) return;
    c.present(cuts.meanShotSeconds, (v) => c.number(v, "cuts.meanShotSeconds", { min: 0.01 }));
    c.present(cuts.tightenPausesOver, (v) => c.number(v, "cuts.tightenPausesOver", { min: 0 }));
    c.present(cuts.cutOn, (v) => c.oneOf(v, "cuts.cutOn", ENUMS.cutOn));
  });
  c.present(style.camera, (camera) => {
    if (!c.object(camera, "camera")) return;
    c.present(camera.punchIn, (punch) => {
      if (!c.object(punch, "camera.punchIn")) return;
      c.present(punch.scale, (v) => c.number(v, "camera.punchIn.scale", { min: 1 }));
      c.present(punch.seconds, (v) => c.number(v, "camera.punchIn.seconds", { min: 0 }));
      c.oneOf(punch.on, "camera.punchIn.on", ENUMS.punchOn);
    });
    c.present(camera.push, (v) => c.object(v, "camera.push"));
    c.present(camera.shake, (v) => c.object(v, "camera.shake"));
  });
  c.present(style.transitions, (transitions) => {
    if (!c.object(transitions, "transitions")) return;
    c.present(transitions.default, (v) => c.oneOf(v, "transitions.default", ENUMS.transition));
    c.present(transitions.kinds, (kinds) => {
      if (!Array.isArray(kinds)) return c.bad("transitions.kinds", "must be a list");
      kinds.forEach((kind, i) => {
        if (!c.object(kind, `transitions.kinds[${i}]`)) return;
        c.oneOf(kind.kind, `transitions.kinds[${i}].kind`, ENUMS.transition);
        c.present(kind.seconds, (v) => c.number(v, `transitions.kinds[${i}].seconds`, { min: 0 }));
      });
    });
  });
  c.present(style.overlays, (overlays) => {
    if (!Array.isArray(overlays)) return c.bad("overlays", "must be a list");
    overlays.forEach((overlay, i) => {
      const at = `overlays[${i}]`;
      if (!c.object(overlay, at)) return;
      c.oneOf(overlay.kind, `${at}.kind`, ENUMS.overlay);
      c.present(overlay.text, (v) => typeof v === "string" || c.bad(`${at}.text`, "must be a string"));
      checkPosition(c, overlay.position, `${at}.position`);
      checkAnchor(c, overlay.from, `${at}.from`);
      checkAnchor(c, overlay.to, `${at}.to`);
      c.present(overlay.size, (v) => c.number(v, `${at}.size`, { min: 1 }));
      c.present(overlay.color, (v) => c.hex(v, `${at}.color`));
      checkStroke(c, overlay.stroke, `${at}.stroke`);
    });
  });
  c.present(style.broll, (broll) => {
    if (!c.object(broll, "broll")) return;
    c.present(broll.coverage, (v) => c.number(v, "broll.coverage", { min: 0, max: 1 }));
    c.present(broll.mode, (v) => c.oneOf(v, "broll.mode", ENUMS.broll));
    c.present(broll.meanSeconds, (v) => c.number(v, "broll.meanSeconds", { min: 0 }));
  });
  c.present(style.sound, (sound) => {
    if (!c.object(sound, "sound")) return;
    c.present(sound.music, (music) => {
      if (!c.object(music, "sound.music")) return;
      c.present(music.level, (v) => c.number(v, "sound.music.level", { max: 0 }));
      c.present(music.duckUnderSpeech, (v) => c.number(v, "sound.music.duckUnderSpeech"));
    });
    c.present(sound.sfx, (sfx) => {
      if (!Array.isArray(sfx)) return c.bad("sound.sfx", "must be a list");
      sfx.forEach((effect, i) => {
        if (!c.object(effect, `sound.sfx[${i}]`)) return;
        c.text(effect.on, `sound.sfx[${i}].on`);
        c.text(effect.kind, `sound.sfx[${i}].kind`);
        c.present(effect.level, (v) => c.number(v, `sound.sfx[${i}].level`, { max: 0 }));
      });
    });
  });
  c.present(style.grade, (grade) => { if (c.object(grade, "grade")) for (const key of ["contrast", "saturation", "temperature", "vignette"]) c.present(grade[key], (v) => c.number(v, `grade.${key}`)); });
  return c.errors;
}
