// The scoring half of match.mjs. Pure: no files and no ffmpeg, so the tests can run it anywhere.

// What a person sees when two videos are "the same video". Each line is scored 0-3 by looking at pair.jpg:
// 0 different, 1 same idea, 2 close, 3 cannot tell them apart on this line. Weights sum to 100.
// The lines marked `still` are the ones a single frame can show; a still-against-still round scores only those.
export const RUBRIC = [
  { id: "camera", still: true, weight: 14, ask: "Camera height, tilt and distance: where the lens sits and what it looks up or down at" },
  { id: "framing", still: true, weight: 12, ask: "Where the subject sits in the frame and how much of it they fill, read as fractions of width and height" },
  { id: "setting", still: true, weight: 10, ask: "The kind of place and what is behind the subject" },
  { id: "foreground", still: true, weight: 8, ask: "Objects between the lens and the subject, and at the frame edges" },
  { id: "light", still: true, weight: 10, ask: "Light direction, warmth and brightness; the overall colour of the frame" },
  { id: "action", weight: 12, ask: "What the subject does in each beat, in the same order and at the same moments" },
  { id: "gaze", still: true, weight: 6, ask: "Where the subject looks: at the lens, at their work, away" },
  { id: "textLayout", weight: 10, ask: "On-screen text: typeface, size, colour, outline, position and line breaks" },
  { id: "textTiming", weight: 8, ask: "When each piece of text appears and leaves" },
  { id: "cuts", weight: 6, ask: "Number of cuts, where they fall and what kind they are" },
  { id: "sound", weight: 4, ask: "Speech, music or silence, in the same places" },
];

/** Mean brightness, saturation and colour balance across the frames signalstats printed. */
export function pictureStats(text) {
  const mean = (key) => {
    const values = [...text.matchAll(new RegExp(`lavfi\\.signalstats\\.${key}=([\\d.]+)`, "g"))].map((m) => Number(m[1]));
    return values.length ? +(values.reduce((a, b) => a + b, 0) / values.length).toFixed(2) : null;
  };
  // U below 128 with V above it is a warm frame; the reverse is a cool one.
  const u = mean("UAVG"), v = mean("VAVG");
  return { brightness: mean("YAVG"), saturation: mean("SATAVG"), warmth: u === null || v === null ? null : +(v - u).toFixed(2) };
}

const closeness = (a, b, span) => (a === null || b === null ? null : Math.max(0, 1 - Math.abs(a - b) / span));

/** Scores from 0 to 1 for what ffmpeg can measure. A line that does not apply (a still has no cuts) is null. */
export function measuredScores(reference, ours) {
  const out = {};
  const both = !reference.still && !ours.still;
  out.length = both
    ? { score: closeness(ours.seconds, reference.seconds, reference.seconds * 0.5), note: `${ours.seconds.toFixed(1)} s against ${reference.seconds.toFixed(1)} s` }
    : { score: null, note: "a still has no length" };
  if (both) {
    // Cuts are compared as fractions of running time, each of ours matched to the nearest reference cut.
    const r = reference.cuts.map((t) => t / reference.seconds), o = ours.cuts.map((t) => t / ours.seconds);
    const count = closeness(o.length, r.length, Math.max(2, r.length));
    const place = r.length && o.length ? r.reduce((sum, t) => sum + Math.max(0, 1 - Math.min(...o.map((x) => Math.abs(x - t))) / 0.1), 0) / r.length : (r.length === o.length ? 1 : 0);
    out.cutPlaces = { score: +(0.5 * count + 0.5 * place).toFixed(3), note: `${o.length} cut(s) at ${ours.cuts.map((t) => t.toFixed(1)).join(", ") || "none"} against ${r.length} at ${reference.cuts.map((t) => t.toFixed(1)).join(", ") || "none"}` };
  } else out.cutPlaces = { score: null, note: "a still has no cuts" };
  const p = reference.picture, q = ours.picture;
  out.brightness = { score: closeness(q.brightness, p.brightness, 60), note: `${q.brightness} against ${p.brightness} (0-255)` };
  out.saturation = { score: closeness(q.saturation, p.saturation, 40), note: `${q.saturation} against ${p.saturation}` };
  out.warmth = { score: closeness(q.warmth, p.warmth, 30), note: `${q.warmth} against ${p.warmth} (higher is warmer)` };
  if (both) {
    // A track that is silent for nearly all of its length counts as no sound, whatever its container says.
    const has = (m) => Boolean(m.audio) && m.audio.lufs !== null && m.audio.lufs > -50 && m.audio.silentShare < 0.9;
    out.soundPresent = { score: has(reference) === has(ours) ? 1 : 0, note: `ours ${has(ours) ? "has" : "has no"} sound, the reference ${has(reference) ? "has" : "has none"}` };
  } else out.soundPresent = { score: null, note: "a still has no sound" };
  for (const item of Object.values(out)) if (item.score !== null) item.score = +item.score.toFixed(3);
  return out;
}

/** One number out of 100: 90% from the rubric filled by looking, 10% from the measured lines, which flatter a weak remake. */
export function total(scores, measured) {
  const used = RUBRIC.filter(({ id }) => scores[id]), weights = used.reduce((sum, { weight }) => sum + weight, 0);
  const looked = 100 * used.reduce((sum, { id, weight }) => sum + weight * scores[id].score / 3, 0) / weights;
  const lines = Object.values(measured).map((item) => item.score).filter((value) => value !== null);
  const numbers = lines.length ? 100 * lines.reduce((a, b) => a + b, 0) / lines.length : null;
  return { score: Math.round(numbers === null ? looked : 0.9 * looked + 0.1 * numbers), looked: Math.round(looked), measured: numbers === null ? null : Math.round(numbers) };
}

/** Rubric lines below 3 and measured lines below 0.7, ordered by how many points each one is costing. */
export function weakest(scores, measured) {
  const looked = RUBRIC.filter(({ id }) => scores[id] && scores[id].score < 3).map(({ id, weight }) => ({ id, score: `${scores[id].score}/3`, note: scores[id].note, cost: 0.9 * weight * (3 - scores[id].score) / 3 }));
  const lines = Object.entries(measured).filter(([, item]) => item.score !== null);
  const numbers = lines.filter(([, item]) => item.score < 0.7).map(([id, item]) => ({ id, score: item.score.toFixed(2), note: item.note, cost: 10 * (1 - item.score) / lines.length }));
  return [...looked, ...numbers].sort((a, b) => b.cost - a.cost).map(({ cost, ...rest }) => ({ ...rest, points: +cost.toFixed(1) }));
}
