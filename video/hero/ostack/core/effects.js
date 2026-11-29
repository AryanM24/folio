// Where a style's timed parts fall on this video: overlay windows, punch-ins and transitions, all in output seconds
// and all pure functions of time. Anything tied to speech is placed from the clip's own word timings, so a new take
// or a changed script moves it without hand edits. Shared by the page, the audits and the sound scripts.
import { clamp, outCubic, rand } from "./motion.js";
import { TRANSITION_SECONDS } from "./style.js";

/** Output seconds for "start", "end", a number of seconds or { word: n } (the start of that word in the script). */
export function resolveAnchor(anchor, words, total, shots = null, side = "start") {
  if (anchor === "start") return 0;
  if (anchor === "end") return total;
  if (typeof anchor === "number") return Math.min(anchor, total);
  // { "shot": "<id>" } is that shot's first frame as a start and its last as an end, so nothing is typed by hand.
  if (typeof anchor.shot === "string") { const shot = shots?.[anchor.shot]; return shot ? (side === "end" ? shot.end : shot.at) : null; }
  return words[anchor.word]?.start ?? null;
}

/**
 * Emphasis is the first word of each sentence after the opening one. A script with no sentence punctuation falls
 * back to the first word after each pause of 0.3 s or more.
 */
export function emphasisTimes(words) {
  const after = (test) => words.filter((word, i) => i > 0 && test(words[i - 1], word)).map((word) => word.start);
  const sentences = after((previous) => /[.!?]["')\]]?$/.test(previous.text));
  return sentences.length ? sentences : after((previous, word) => word.start - previous.end >= 0.3);
}

export function stylePlan(style, { TOTAL, CUTS, SHOTS, shotAt }, words) {
  const notes = [];
  const shots = Object.fromEntries(SHOTS.map((shot) => [shot.id, shot]));
  const at = (anchor, field, side = "start") => {
    const t = resolveAnchor(anchor, words, TOTAL, shots, side);
    if (t === null) notes.push(anchor.shot ? `${field} (no shot "${anchor.shot}" in the plan)` : `${field} (word ${anchor.word} is past the last word, ${words.length - 1})`);
    return t;
  };
  const times = (anchors, field) => anchors.map((anchor, i) => at(anchor, `${field}[${i}]`)).filter((t) => t !== null);
  const overlays = [];
  for (const [i, overlay] of (style?.overlays ?? []).entries()) {
    const from = at(overlay.from, `overlays[${i}].from`), to = at(overlay.to, `overlays[${i}].to`, "end") ?? TOTAL;
    if (from === null) continue;
    if (!(to > from)) { notes.push(`overlays[${i}] (it ends at ${to.toFixed(2)}s, before it starts at ${from.toFixed(2)}s)`); continue; }
    // A stack's lines arrive in order: at their own anchor, or `every` seconds after the line before.
    let lines = null, settled = from + overlay.enter.seconds;
    if (overlay.lines) {
      let last = from - overlay.every;
      lines = overlay.lines.map((line, j) => {
        const own = line.from === null ? null : at(line.from, `overlays[${i}].lines[${j}].from`);
        last = line.text.trim() ? Math.max(from, own ?? last + overlay.every) : last;
        return { text: line.text, at: last };
      });
      settled = Math.max(...lines.map((line) => line.at)) + overlay.enter.seconds;
    }
    // `settled` is when the overlay has fully arrived and holds still, for the stillness audit.
    overlays.push({ ...overlay, lines, at: from, end: to, settled });
    continue;
  }

  // Punch-ins toggle: the first one zooms in, the next returns to the full frame, and so on.
  const punch = style?.camera?.punchIn ?? null, push = style?.camera?.push ?? null;
  const toggles = [...new Set(!punch ? [] : punch.at ? times(punch.at, "camera.punchIn.at") : punch.on === "cut" ? CUTS : emphasisTimes(words))]
    .filter((t) => t > 0 && t < TOTAL).sort((a, b) => a - b);
  const cameraAt = (t) => {
    const shot = shotAt(t);
    if (shot.kind !== "clip") return 1;
    let scale = typeof shot.zoom === "number" && shot.zoom >= 1 && shot.zoom <= 2 ? shot.zoom : 1;
    if (push) scale *= 1 + (push.scale - 1) * clamp((t - shot.at) / shot.len);
    let count = 0;
    while (count < toggles.length && toggles[count] <= t + 1e-9) count++;
    if (count) {
      const k = punch.seconds > 0 ? outCubic(clamp((t - toggles[count - 1]) / punch.seconds)) : 1;
      scale *= count % 2 ? 1 + (punch.scale - 1) * k : punch.scale - (punch.scale - 1) * k;
    }
    return scale;
  };

  // Handheld drift: two slow sines per axis with seeded phases, so it wanders without repeating soon and every
  // frame is the same on every page. Offsets are in style pixels; the page scales the footage up so no edge shows.
  const shake = style?.camera?.shake ?? null;
  const shakeAt = (t) => {
    if (!shake || shotAt(t).kind !== "clip") return { x: 0, y: 0 };
    const w = 2 * Math.PI * shake.frequency, ph = (n) => rand(shake.seed + n) * 2 * Math.PI;
    return {
      x: shake.amplitude * (0.62 * Math.sin(w * t + ph(1)) + 0.38 * Math.sin(w * 1.83 * t + ph(2))),
      y: shake.amplitude * (0.62 * Math.sin(w * 0.87 * t + ph(3)) + 0.38 * Math.sin(w * 2.11 * t + ph(4))),
    };
  };

  // The default transition plays on every cut; a shot's own `transition` replaces it for the cut into that shot;
  // a kind with `at` also plays at those times.
  const seconds = { ...TRANSITION_SECONDS, ...Object.fromEntries((style?.transitions?.kinds ?? []).map((k) => [k.kind, k.seconds])) };
  const events = [];
  for (const cut of CUTS) {
    const own = SHOTS.find((shot) => Math.abs(shot.at - cut) < 1e-6)?.transition;
    const kind = own?.kind ?? style?.transitions?.default ?? "cut";
    if (kind === "flash" || kind === "fade") events.push({ at: cut, kind, seconds: own?.seconds > 0 ? own.seconds : seconds[kind] });
    else if (kind !== "cut") notes.push(`transition "${kind}" at ${cut.toFixed(2)}s`);
  }
  for (const [i, kind] of (style?.transitions?.kinds ?? []).entries()) {
    for (const t of kind.at ? times(kind.at, `transitions.kinds[${i}].at`) : []) events.push({ at: t, kind: kind.kind, seconds: kind.seconds });
  }
  // A flash peaks on its frame and decays; a fade dips to black, centred on its time.
  const fxAt = (t) => {
    let flash = 0, fade = 0;
    for (const e of events) {
      if (e.kind === "flash" && t >= e.at - 1e-9 && t < e.at + e.seconds) flash = Math.max(flash, 0.9 * (1 - (t - e.at) / e.seconds));
      if (e.kind === "fade") fade = Math.max(fade, 1 - Math.abs(t - e.at) / (e.seconds / 2));
    }
    return { flash: clamp(flash), fade: clamp(fade) };
  };
  return { overlays, toggles, events, cameraAt, shakeAt, fxAt, notes };
}
