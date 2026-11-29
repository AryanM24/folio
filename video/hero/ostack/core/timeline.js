// Turns edit/timeline.js into output times. One timeline drives the picture, the mix, the sound effects and the
// audits, so nothing can drift.
//
// Times in edit/ are written on each shot's own clock: for a clip, seconds in the source file (the clock its
// transcript uses); for a UI shot or the end card, seconds from the start of the shot. A clip may keep only some of
// its source (`keep: [[from, to], ...]`, light cuts for a reel); a time inside a removed stretch lands exactly on the
// cut, so a headline that ends and the next that starts in a removed pause change at the cut and nothing jumps.
// `format` names the kind of video (`ugc` and so on) so the audits can apply that format's own rules. A shot keeps
// any extra field it is given, such as `zoom` or `transition`, which the style layer reads.
export function build({ canvas = { width: 1920, height: 1080 }, fps = 30, layout = "side", format = null, shots, headlines = [], narration = [], music = null }) {
  const ids = new Set();
  const frames = (seconds) => Math.round(seconds * fps);
  let at = 0;
  const SHOTS = shots.map((shot) => {
    if (!shot.id || ids.has(shot.id)) throw new Error(`Every shot needs its own id (${shot.id ?? "missing"})`);
    ids.add(shot.id);
    const sourced = shot.kind === "clip" || (shot.kind === "end" && shot.file && shot.to != null);
    const keep = sourced ? shot.keep ?? [[shot.from ?? 0, shot.to]] : null;
    if (keep && keep.some(([a, b]) => !(b > a))) throw new Error(`Shot "${shot.id}" needs from and to (or keep ranges), in source seconds`);
    // Each kept range is a whole number of output frames, so picture and sound cut on the same frame.
    const ranges = keep?.map(([a, b]) => ({ from: a, to: b, frames: frames(b - a) }));
    const len = ranges ? ranges.reduce((n, r) => n + r.frames, 0) / fps : shot.len;
    if (!(len > 0)) throw new Error(`Shot "${shot.id}" needs ${shot.kind === "clip" ? "from and to" : "len"} (seconds)`);
    // `speech: "take2.wav"` replaces the shot's own sound with media/narration/take2.wav from the shot's first frame.
    const placed = { ...shot, ...(shot.speech ? { mute: true } : {}), from: keep?.[0]?.[0] ?? 0, len, at, end: at + len, ranges };
    at += len;
    return placed;
  });
  const SHOT = Object.fromEntries(SHOTS.map((shot) => [shot.id, shot]));
  const TOTAL = at;
  // 99 means "to the last frame": a headline or card that never leaves.
  const HOLD = TOTAL + 1;
  /** A time on a shot's clock, in output seconds. */
  const place = (id, t) => {
    const shot = SHOT[id];
    if (!shot) throw new Error(`No shot "${id}"`);
    if (t >= 99) return HOLD;
    if (!shot.ranges) return shot.at + t;
    let out = 0;
    for (const [i, r] of shot.ranges.entries()) {
      // Before the first kept range it extrapolates, so a hook can start a beat before the first frame.
      if (t < r.from) return shot.at + (i === 0 ? t - r.from : out);
      if (t < r.to) return shot.at + out + Math.min(t - r.from, r.frames / fps);
      out += r.frames / fps;
    }
    return shot.at + out + (t - shot.ranges.at(-1).to);
  };
  /** Whether a source time on a clip survives its cuts. */
  const kept = (id, t) => SHOT[id]?.ranges?.some((r) => t >= r.from && t < r.from + r.frames / fps) ?? true;
  // [shot, start, end, side, "line one|line two", { hook, logo }]: short paraphrases of what is said.
  const HEADLINES = headlines.map(([id, start, end, side, text, options = {}]) => ({
    at: place(id, start), end: place(id, end), side, lines: text.split("|"), hook: Boolean(options.hook), logo: options.logo ?? null,
  }));
  // [shot, start, file]: narration in media/narration/<file>.wav, with word timings in media/words/<file>.json.
  // A replacement speech track is narration that starts with its shot and never runs past it. `file` is the name its
  // word timings use (media/words/<file>.json); `source` is the audio file under media/narration/.
  const NARRATION = [
    ...narration.map(([id, start, file]) => ({ at: place(id, start), file })),
    ...SHOTS.filter((shot) => shot.speech).map((shot) => ({ at: shot.at, file: String(shot.speech).replace(/\.[a-z0-9]+$/i, ""), source: /\.[a-z0-9]+$/i.test(shot.speech) ? shot.speech : `${shot.speech}.wav`, len: shot.len, shot: shot.id })),
  ];
  const shotAt = (t) => {
    for (let i = SHOTS.length - 1; i >= 0; i--) if (t >= SHOTS[i].at - 1e-9) return SHOTS[i];
    return SHOTS[0];
  };
  // Every cut: between shots and inside a clip's kept ranges (jump cuts).
  const CUTS = SHOTS.flatMap((shot, i) => {
    const inside = [];
    let out = shot.at;
    for (const r of (shot.ranges ?? []).slice(0, -1)) { out += r.frames / fps; inside.push(out); }
    return [...(i > 0 ? [shot.at] : []), ...inside];
  });
  return {
    WIDTH: canvas.width, HEIGHT: canvas.height, FPS: fps, FRAMES: frames(TOTAL), TOTAL, LAYOUT: layout, FORMAT: format,
    SHOTS, SHOT, HEADLINES, NARRATION, MUSIC: music, CUTS, place, kept, shotAt,
  };
}
