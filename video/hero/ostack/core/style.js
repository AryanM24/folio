// Reads edit/style.json (the shared video-skills contract) into the values the renderer uses. A missing or null
// section keeps the house default for that section. A field the renderer cannot honour is left out of the picture and
// named in `unsupported`; nothing here fails a render. Sizes stay in the style's own canvas pixels.
const CASES = ["upper", "lower", "sentence", "asis"];
const ACTIVE = ["none", "color", "underline", "scale", "box", "fill"];
const ENTER = ["none", "pop", "fade", "slide"];
const PUNCH = ["emphasis", "cut", "none"];
const TRANSITIONS = ["cut", "flash", "fade"];
const OVERLAYS = ["header", "sticker", "progress", "image", "stack"];
export const TRANSITION_SECONDS = { flash: 0.1, fade: 0.3 };
// Phone apps cover these edges (top bar, caption and buttons, right rail). Used when the style names no safe area.
export const SAFE = { top: 200, bottom: 350, left: 60, right: 120 };

const isObject = (v) => v !== null && typeof v === "object" && !Array.isArray(v);

export function parseStyle(raw) {
  if (!isObject(raw)) throw new Error("edit/style.json must hold one JSON object");
  const unsupported = [];
  const skip = (field, why) => { unsupported.push(why ? `${field} (${why})` : field); };
  const number = (v, field, fallback, min = -Infinity, max = Infinity) => {
    if (v === undefined || v === null) return fallback;
    if (typeof v === "number" && Number.isFinite(v) && v >= min && v <= max) return v;
    skip(field, `expected a number${Number.isFinite(min) ? ` from ${min}` : ""}${Number.isFinite(max) ? ` to ${max}` : ""}`);
    return fallback;
  };
  const choice = (v, field, list, fallback) => {
    if (v === undefined || v === null) return fallback;
    if (list.includes(v)) return v;
    skip(field, `"${v}" is not rendered; ${list.join(", ")} are`);
    return fallback;
  };
  const text = (v, field, fallback) => {
    if (v === undefined || v === null) return fallback;
    if (typeof v === "string" && v.trim()) return v;
    skip(field, "expected text");
    return fallback;
  };
  // undefined keeps the fallback, null turns the part off.
  const part = (v, field, fallback, read) => {
    if (v === undefined) return fallback;
    if (v === null) return null;
    if (isObject(v)) return read(v);
    skip(field, "expected an object or null");
    return fallback;
  };
  const stroke = (v, field, fallback) => part(v, field, fallback, (s) => ({ color: text(s.color, `${field}.color`, "#000000"), width: number(s.width, `${field}.width`, 8, 0, 60) }));
  const box = (v, field) => part(v, field, null, (b) => ({
    color: text(b.color, `${field}.color`, "#000000"), opacity: number(b.opacity, `${field}.opacity`, 0.6, 0, 1),
    radius: number(b.radius, `${field}.radius`, 12, 0, 400), padding: number(b.padding, `${field}.padding`, 14, 0, 200),
  }));
  const shadow = (v, field) => part(v, field, null, (s) => ({ color: text(s.color, `${field}.color`, "#000000"), blur: number(s.blur, `${field}.blur`, 8, 0, 200), y: number(s.y, `${field}.y`, 4, -200, 200) }));
  const position = (v, field, fallback) => part(v, field, fallback, (p) => ({ x: number(p.x, `${field}.x`, fallback.x, 0, 1), y: number(p.y, `${field}.y`, fallback.y, 0, 1) })) ?? fallback;
  const enter = (v, field, fallback) => part(v, field, fallback, (e) => ({ kind: choice(e.kind, `${field}.kind`, ENTER, fallback.kind), seconds: number(e.seconds, `${field}.seconds`, 0.08, 0, 2) })) ?? { kind: "none", seconds: 0 };
  const anchor = (v, field, fallback) => {
    if (v === undefined || v === null) return fallback;
    if (v === "start" || v === "end" || (typeof v === "number" && Number.isFinite(v) && v >= 0)) return v;
    if (isObject(v) && Number.isInteger(v.word) && v.word >= 0) return { word: v.word };
    if (isObject(v) && typeof v.shot === "string" && v.shot) return { shot: v.shot };
    skip(field, 'expected "start", "end", seconds, {"word": n} or {"shot": "<id>"}');
    return fallback;
  };
  const font = (v, field, fallback = { family: null, weight: 800, file: null }) => part(v, field, fallback, (f) => ({
    family: text(f.family, `${field}.family`, null), weight: number(f.weight, `${field}.weight`, fallback.weight, 100, 900), file: text(f.file, `${field}.file`, null),
  })) ?? fallback;
  const section = (name) => {
    const v = raw[name];
    if (v === undefined || v === null) return null;
    if (isObject(v) || (name === "overlays" && Array.isArray(v))) return v;
    skip(name, "expected an object or null");
    return null;
  };

  if (raw.version !== 1) skip("version", "this renderer reads version 1");
  const style = { name: typeof raw.name === "string" ? raw.name : null, canvas: null, captions: null, camera: null, transitions: null, overlays: [], broll: { mode: "full" }, sound: null, grade: null };

  const canvas = section("canvas");
  if (canvas) {
    const width = number(canvas.width, "canvas.width", null, 16, 8192), height = number(canvas.height, "canvas.height", null, 16, 8192);
    const safe = part(canvas.safe, "canvas.safe", null, (s) => Object.fromEntries(Object.keys(SAFE).map((side) => [side, number(s[side], `canvas.safe.${side}`, SAFE[side], 0, 4000)])));
    if (width && height) style.canvas = { width, height, safe };
  }

  const c = section("captions");
  if (c) {
    // `fill`: words already spoken are drawn in full and the words still to come at `dim` opacity (karaoke).
    const active = part(c.active, "captions.active", { mode: "none", color: "#ffe600", scale: 1, dim: 0.45 }, (a) => ({
      mode: choice(a.mode, "captions.active.mode", ACTIVE, "none"), color: text(a.color, "captions.active.color", "#ffe600"), scale: number(a.scale, "captions.active.scale", 1, 0.5, 3),
      dim: number(a.dim, "captions.active.dim", 0.45, 0, 1),
    })) ?? { mode: "none", color: "#ffe600", scale: 1, dim: 0.45 };
    style.captions = {
      enabled: c.enabled !== false, font: font(c.font, "captions.font"), size: number(c.size, "captions.size", 72, 8, 600),
      case: choice(c.case, "captions.case", CASES, "asis"), color: text(c.color, "captions.color", "#ffffff"),
      stroke: stroke(c.stroke, "captions.stroke", { color: "#000000", width: 8 }), box: box(c.box, "captions.box"), shadow: shadow(c.shadow, "captions.shadow"),
      position: position(c.position, "captions.position", { x: 0.5, y: 0.72 }),
      maxWords: number(c.maxWords, "captions.maxWords", 3, 1, 12), maxChars: number(c.maxChars, "captions.maxChars", null, 1, 200),
      // How wide a caption may run before it wraps, as a fraction of the frame; lines are centred or share a left edge.
      width: number(c.width, "captions.width", null, 0.1, 1), align: choice(c.align, "captions.align", ["center", "left"], "center"),
      lineHeight: number(c.lineHeight, "captions.lineHeight", 1.18, 0.8, 2.5),
      // false drops commas and full stops from the words on screen, as phone auto-captions do.
      punctuation: c.punctuation !== false,
      // Extra space between letters, in ems; phone-native type sits slightly tight (about -0.02).
      letterSpacing: number(c.letterSpacing, "captions.letterSpacing", 0, -0.1, 0.4),
      active, enter: enter(c.enter, "captions.enter", { kind: "none", seconds: 0 }),
    };
  }

  // Cut pacing and B-roll describe the reference. They guide the shot plan; the renderer plays the timeline it is given.
  if (section("cuts")) skip("cuts", "pacing guidance for the shot plan: set keep ranges with scripts/pauses.mjs");
  const broll = section("broll");
  style.broll = { mode: choice(broll?.mode, "broll.mode", ["full", "inset"], "full") };
  if (broll && (broll.coverage != null || broll.meanSeconds != null)) skip("broll.coverage", "coverage and meanSeconds are pacing guidance: place cutaways in edit/cutaways.json");

  const camera = section("camera");
  if (camera) {
    const punchIn = part(camera.punchIn, "camera.punchIn", null, (p) => ({
      scale: number(p.scale, "camera.punchIn.scale", 1.12, 1, 2), seconds: number(p.seconds, "camera.punchIn.seconds", 0.12, 0, 2),
      on: choice(p.on, "camera.punchIn.on", PUNCH, "emphasis"),
      at: Array.isArray(p.at) ? p.at.map((v, i) => anchor(v, `camera.punchIn.at[${i}]`, null)).filter((v) => v !== null) : null,
      origin: position(p.origin, "camera.punchIn.origin", { x: 0.5, y: 0.4 }),
    }));
    const push = part(camera.push, "camera.push", null, (p) => ({ scale: number(p.scale, "camera.push.scale", 1.06, 1, 2) }));
    // Handheld drift: amplitude in pixels, frequency in sways per second, and a seed that fixes the path.
    const shake = part(camera.shake, "camera.shake", null, (h) => ({
      amplitude: number(h.amplitude, "camera.shake.amplitude", 6, 0, 60), frequency: number(h.frequency, "camera.shake.frequency", 0.5, 0.05, 8), seed: number(h.seed, "camera.shake.seed", 1, 0, 1e6),
    }));
    style.camera = { punchIn: punchIn?.on === "none" ? null : punchIn, push, shake: shake?.amplitude ? shake : null };
  }

  const transitions = section("transitions");
  if (transitions) {
    const kinds = [];
    for (const [i, kind] of (Array.isArray(transitions.kinds) ? transitions.kinds : []).entries()) {
      if (!isObject(kind) || !TRANSITIONS.includes(kind.kind)) { skip(`transitions.kinds[${i}]`, `"${kind?.kind}" is not rendered; ${TRANSITIONS.join(", ")} are`); continue; }
      if (kind.kind === "cut") continue;
      kinds.push({ kind: kind.kind, seconds: number(kind.seconds, `transitions.kinds[${i}].seconds`, TRANSITION_SECONDS[kind.kind], 0.01, 3),
        at: Array.isArray(kind.at) ? kind.at.map((v, j) => anchor(v, `transitions.kinds[${i}].at[${j}]`, null)).filter((v) => v !== null) : null });
    }
    style.transitions = { default: choice(transitions.default, "transitions.default", TRANSITIONS, "cut"), kinds };
  }

  for (const [i, o] of (Array.isArray(raw.overlays) ? raw.overlays : []).entries()) {
    const field = `overlays[${i}]`;
    if (!isObject(o) || !OVERLAYS.includes(o.kind)) { skip(field, `"${o?.kind}" is not rendered; ${OVERLAYS.join(", ")} are`); continue; }
    // A stack is several short lines that appear one after another and stay: the hook as text, with or without speech.
    // Each line is text, or { text, from } to time it itself; "" leaves a blank line. `every` spaces the untimed ones.
    let lines = null;
    if (o.kind === "stack") {
      const given = Array.isArray(o.lines) ? o.lines : typeof o.text === "string" ? o.text.split("|") : [];
      lines = given.map((line, j) => (typeof line === "string" ? { text: line, from: null } : isObject(line) && typeof line.text === "string" ? { text: line.text, from: anchor(line.from, `${field}.lines[${j}].from`, null) } : null)).filter(Boolean);
      if (!lines.some((line) => line.text.trim())) { skip(`${field}.lines`, "missing"); continue; }
    }
    const body = o.kind === "image" ? text(o.file, `${field}.file`, null) : o.kind === "progress" || o.kind === "stack" ? "" : text(o.text, `${field}.text`, null);
    if (body === null) { if (o.text == null && o.file == null) skip(`${field}.${o.kind === "image" ? "file" : "text"}`, "missing"); continue; }
    style.overlays.push({
      kind: o.kind, text: o.kind === "image" ? "" : body, file: o.kind === "image" ? body : null,
      position: position(o.position, `${field}.position`, { x: 0.5, y: o.kind === "progress" ? 0.985 : 0.12 }),
      from: anchor(o.from, `${field}.from`, "start"), to: anchor(o.to, `${field}.to`, "end"),
      size: number(o.size, `${field}.size`, o.kind === "progress" ? 10 : o.kind === "image" ? 240 : 54, 1, 2000),
      lines, every: number(o.every, `${field}.every`, 0.6, 0, 20), lineHeight: number(o.lineHeight, `${field}.lineHeight`, 1.18, 0.8, 2.5),
      // Its own typeface, or the captions' when it names none. `weight` alone still sets the weight.
      font: o.font === undefined ? null : font(o.font, `${field}.font`, { family: null, weight: number(o.weight, `${field}.weight`, 800, 100, 900), file: null }),
      width: number(o.width, `${field}.width`, null, 0.1, 1), letterSpacing: number(o.letterSpacing, `${field}.letterSpacing`, 0, -0.1, 0.4),
      color: text(o.color, `${field}.color`, "#ffffff"), weight: number(o.weight, `${field}.weight`, 800, 100, 900),
      stroke: stroke(o.stroke, `${field}.stroke`, null), box: box(o.box, `${field}.box`), shadow: shadow(o.shadow, `${field}.shadow`),
      rotate: number(o.rotate, `${field}.rotate`, o.kind === "sticker" ? -4 : 0, -180, 180),
      enter: enter(o.enter, `${field}.enter`, o.kind === "sticker" ? { kind: "pop", seconds: 0.12 } : o.kind === "stack" ? { kind: "fade", seconds: 0.12 } : { kind: "none", seconds: 0 }),
    });
  }

  const sound = section("sound");
  if (sound) {
    const music = part(sound.music, "sound.music", null, (m) => ({ level: number(m.level, "sound.music.level", -22, -60, 0), duckUnderSpeech: number(m.duckUnderSpeech, "sound.music.duckUnderSpeech", -8, -40, 0) }));
    const sfx = [];
    for (const [i, cue] of (Array.isArray(sound.sfx) ? sound.sfx : []).entries()) {
      if (isObject(cue) && cue.on === "cut" && cue.kind === "whoosh") sfx.push({ on: "cut", kind: "whoosh", level: number(cue.level, `sound.sfx[${i}].level`, -18, -60, 0) });
      else skip(`sound.sfx[${i}]`, "only a whoosh on a cut is synthesised");
    }
    style.sound = { music, sfx };
  }

  const grade = section("grade");
  if (grade) {
    if (grade.temperature) skip("grade.temperature");
    style.grade = { contrast: number(grade.contrast, "grade.contrast", 1, 0.2, 3), saturation: number(grade.saturation, "grade.saturation", 1, 0, 3), brightness: number(grade.brightness, "grade.brightness", 1, 0.2, 3), vignette: number(grade.vignette, "grade.vignette", 0, 0, 1) };
  }
  return { style, unsupported };
}

/**
 * The words of one caption, in the style's case. Sentence case capitalises the word that opens a sentence and leaves
 * the rest as transcribed, so names and acronyms keep their capitals. `opens` says the caption starts a sentence.
 */
export function applyCase(words, mode, opens = true) {
  if (mode === "upper") return words.map((w) => w.toUpperCase());
  if (mode === "lower") return words.map((w) => w.toLowerCase());
  if (mode !== "sentence") return [...words];
  return words.map((w, i) => ((i === 0 ? opens : /[.!?]$/.test(words[i - 1])) ? w.charAt(0).toUpperCase() + w.slice(1) : w));
}
