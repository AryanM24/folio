// The ffmpeg half of the teardown: scene cuts, contact sheets, measuring frames and audio. Nothing here calls a
// model or a paid tool. You cannot watch or listen to the video, so every claim about it starts from these outputs.
import { spawnSync } from "node:child_process";
import { existsSync, readdirSync, renameSync, rmSync } from "node:fs";
import { join } from "node:path";
import { parseLoudness, parseSceneScores, parseSilences, sheetLayout, shotsFromScores } from "./teardown-measure.mjs";

export const FF = process.env.FFMPEG ?? "ffmpeg";
const FONTS = [
  "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
  "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
  "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
  "/System/Library/Fonts/Supplemental/Arial Bold.ttf",
  "/Library/Fonts/Arial Bold.ttf",
  "C:/Windows/Fonts/arialbd.ttf",
];
const f2 = (n) => Number(n).toFixed(2);

export function run(args, { binary = false } = {}) {
  const result = spawnSync(FF, ["-hide_banner", "-nostats", ...args], { encoding: binary ? "buffer" : "utf8", maxBuffer: 1 << 30 });
  if (result.error) throw new Error(`Could not run ffmpeg (${FF}). Install it or set FFMPEG=<path>. ${result.error.message}`);
  return result;
}
const must = (result, what) => {
  if (result.status !== 0) throw new Error(`ffmpeg failed ${what}: ${String(result.stderr).trim().split("\n").slice(-3).join(" | ")}`);
  return result;
};
/** Font for the timestamp labels: --font, TEARDOWN_FONT, or the first common bold sans on this machine. */
export const labelFont = (given) => [given, process.env.TEARDOWN_FONT, ...FONTS].find((path) => path && existsSync(path)) ?? null;
// ffmpeg reads ":" and "\" in a filter option as syntax, so a Windows font path needs both escaped.
const fontOption = (font) => `fontfile='${font.replace(/\\/g, "/").replace(/:/g, "\\:")}'`;
// Source time as seconds with two decimals, drawn before any frame is dropped so the label is the frame's own time.
const stamp = (font, size) => `drawtext=${fontOption(font)}:text='%{eif\\:t\\:d}.%{eif\\:(t-floor(t))*100+0.5\\:d\\:2}':fontsize=${size}:fontcolor=white:box=1:boxcolor=black@0.75:boxborderw=4:x=6:y=6`;

/** Scores every frame for scene change and turns the scores into cuts and shots. */
export function detectShots(video, seconds, { threshold, minShot }) {
  const out = must(run(["-v", "error", "-i", video, "-an", "-vf", "scale=320:-2,select='gte(scene,0)',metadata=print:file=-", "-f", "null", "-"]), "scoring scene changes");
  const scores = parseSceneScores(out.stdout);
  if (!scores.length) throw new Error("No frames were scored; the file has no readable video stream.");
  return shotsFromScores(scores, seconds, { threshold, minShot });
}

/**
 * Writes labelled contact sheets. With no range: one frame per second for the whole video, as sheet.jpg, sheet-2.jpg
 * and so on, 24 tiles a sheet. With a range: `fps` frames per second between `from` and `to`, as strip-<from>-<to>.jpg.
 */
export function contactSheets(video, folder, media, { from = null, to = null, fps = null, font = null }) {
  const ranged = from !== null, rate = fps ?? (ranged ? 4 : 1);
  const layout = sheetLayout(media.width, media.height), per = layout.columns * layout.rows;
  const length = media.pictureSeconds ?? media.seconds;
  const start = ranged ? Math.max(0, from) : 0, end = ranged ? Math.min(length, to ?? from + per / rate) : length;
  if (end <= start) throw new Error(`sheet: --to (${end}) must be after --from (${start})`);
  // A short video or range gets only the rows it fills.
  const count = Math.floor((end - start) * rate - 0.001) + 1, rows = Math.min(layout.rows, Math.ceil(count / layout.columns));
  const base = ranged ? `strip-${f2(start)}-${f2(end)}` : "sheet";
  for (const name of readdirSync(folder)) if (name === `${base}.jpg` || name.startsWith(`${base}-`)) rmSync(join(folder, name));
  // Keep the first frame at or after each step, so a tile's label is that frame's own time in the source.
  const pick = `select='isnan(prev_t)+gt(floor((t-${start})*${rate}+0.001),floor((prev_t-${start})*${rate}+0.001))'`;
  const filters = [`scale=${layout.width}:${layout.height}`, ...(font ? [stamp(font, 22)] : []), pick, `tile=${layout.columns}x${rows}:padding=4:margin=4:color=0x202020`];
  must(run(["-v", "error", "-y", ...(ranged ? ["-ss", String(start), "-to", String(end), "-copyts"] : []), "-i", video, "-an", "-vf", filters.join(","), "-fps_mode", "passthrough", "-q:v", "3", join(folder, `${base}-%d.jpg`)]), "writing the contact sheet");
  const pages = readdirSync(folder).filter((name) => name.startsWith(`${base}-`) && /-\d+\.jpg$/.test(name)).sort((a, b) => Number(a.match(/-(\d+)\.jpg$/)[1]) - Number(b.match(/-(\d+)\.jpg$/)[1]));
  if (!pages.length) throw new Error("sheet: ffmpeg wrote no image; check the range against the video's length.");
  return pages.map((name, i) => {
    const file = i === 0 ? `${base}.jpg` : `${base}-${i + 1}.jpg`;
    renameSync(join(folder, name), join(folder, file));
    const first = start + i * per / rate, last = Math.min(start + (count - 1) / rate, first + (per - 1) / rate);
    return { file, from: +f2(first), to: +f2(last), step: 1 / rate, columns: layout.columns, labelled: Boolean(font) };
  });
}

/** One full-size frame, optionally with a grid every tenth of the width and height so positions can be read off. */
export function fullFrame(video, folder, media, at, { grid = false, font = null }) {
  const file = `frame-${f2(at)}${grid ? "-grid" : ""}.jpg`, size = Math.max(16, Math.round(media.height / 50));
  const filters = [];
  if (grid) {
    filters.push("drawgrid=w=iw/10:h=ih/10:t=2:c=yellow@0.7");
    if (font) {
      for (let i = 1; i < 10; i++) {
        filters.push(`drawtext=${fontOption(font)}:text='y 0.${i}':fontsize=${size}:fontcolor=yellow:box=1:boxcolor=black@0.75:x=4:y=h*${i}/10-th-4`);
        filters.push(`drawtext=${fontOption(font)}:text='x 0.${i}':fontsize=${size}:fontcolor=yellow:box=1:boxcolor=black@0.75:x=w*${i}/10+4:y=4`);
      }
    }
  }
  must(run(["-v", "error", "-y", "-ss", String(at), "-i", video, "-an", "-frames:v", "1", ...(filters.length ? ["-vf", filters.join(",")] : []), "-q:v", "2", join(folder, file)]), `reading the frame at ${at}s`);
  return file;
}

/**
 * The colours that fill a region of one frame, most common first. `region` is x0,y0,x1,y1 as fractions of the
 * frame. Pixels are grouped into 16 levels per channel; each group reports its average colour and share.
 */
export function regionColours(video, media, at, region) {
  const [x0, y0, x1, y1] = region;
  const w = Math.max(2, Math.round((x1 - x0) * media.width)), h = Math.max(2, Math.round((y1 - y0) * media.height));
  const crop = `crop=${w}:${h}:${Math.round(x0 * media.width)}:${Math.round(y0 * media.height)}`;
  const raw = must(run(["-v", "error", "-ss", String(at), "-i", video, "-an", "-frames:v", "1", "-vf", crop, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], { binary: true }), "sampling colours").stdout;
  const groups = new Map(), pixels = Math.floor(raw.length / 3);
  for (let i = 0; i < pixels * 3; i += 3) {
    const key = (raw[i] >> 4 << 8) | (raw[i + 1] >> 4 << 4) | (raw[i + 2] >> 4);
    const group = groups.get(key) ?? groups.set(key, [0, 0, 0, 0]).get(key);
    group[0] += raw[i]; group[1] += raw[i + 1]; group[2] += raw[i + 2]; group[3]++;
  }
  const hex = (n) => Math.round(n).toString(16).padStart(2, "0");
  return [...groups.values()].sort((a, b) => b[3] - a[3]).slice(0, 6)
    .map(([r, g, b, n]) => ({ color: `#${hex(r / n)}${hex(g / n)}${hex(b / n)}`, share: +(n / pixels).toFixed(3) }));
}

/** Writes mono 16 kHz audio.wav for transcription and measures loudness and silences of `minimum` seconds or more. */
export function analyseAudio(video, folder, seconds, { noise = -35, minimum = 0.25 }) {
  const file = "audio.wav";
  must(run(["-v", "error", "-y", "-i", video, "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", join(folder, file)]), "extracting audio");
  const log = must(run(["-i", video, "-vn", "-af", `silencedetect=noise=${noise}dB:d=${minimum},volumedetect,ebur128=peak=true`, "-f", "null", "-"]), "measuring audio").stderr;
  const silences = parseSilences(log, seconds, minimum), silent = silences.reduce((sum, gap) => sum + gap.seconds, 0);
  return { file, noiseDb: noise, minimumSeconds: minimum, ...parseLoudness(log), silences, silentShare: +(silent / seconds).toFixed(3) };
}
