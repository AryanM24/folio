// Thin ffmpeg helpers. You cannot listen to audio, so every claim about it comes from these measurements.
import { spawn, spawnSync } from "node:child_process";
import { FF } from "./config.mjs";

export const ffmpeg = (args) => new Promise((ok, fail) => {
  const run = spawn(FF, ["-y", "-hide_banner", "-loglevel", "error", ...args], { stdio: ["ignore", "inherit", "inherit"] });
  run.on("error", fail);
  run.on("exit", (code) => (code === 0 ? ok() : fail(new Error(`ffmpeg exited ${code} writing ${args.at(-1)}`))));
});
export const ffmpegSync = (args) => {
  const run = spawnSync(FF, ["-v", "error", "-y", ...args]);
  if (run.status !== 0) throw new Error(run.stderr?.toString() || `ffmpeg failed writing ${args.at(-1)}`);
};
const analyse = (file, af) => spawnSync(FF, ["-hide_banner", "-nostats", "-i", file, "-af", af, "-f", "null", "-"], { encoding: "utf8", maxBuffer: 1 << 26 }).stderr;

/** Duration, frame rate and audio channels, read from ffmpeg's own description of the file. */
export function probe(file) {
  const text = spawnSync(FF, ["-hide_banner", "-i", file], { encoding: "utf8" }).stderr;
  const [, h, m, s] = text.match(/Duration: (\d+):(\d+):([\d.]+)/) ?? [];
  const audio = text.match(/Audio: .*?, (\d+) Hz, ([^,]+)/);
  return {
    duration: h ? Number(h) * 3600 + Number(m) * 60 + Number(s) : 0,
    fps: Number(text.match(/, ([\d.]+) fps/)?.[1] ?? 0),
    width: Number(text.match(/Video: .*?, (\d{2,5})x(\d{2,5})/)?.[1] ?? 0), height: Number(text.match(/Video: .*?, (\d{2,5})x(\d{2,5})/)?.[2] ?? 0),
    audio: Boolean(audio),
    channels: audio ? (/mono/.test(audio[2]) ? 1 : 2) : 0,
  };
}
/** Integrated loudness (LUFS) and true peak (dBFS), optionally after a filter such as a pan. */
export function loudness(file, af = "") {
  const text = analyse(file, `${af ? `${af},` : ""}ebur128=peak=true`);
  const integrated = text.match(/I:\s+(-?[\d.]+) LUFS/g)?.at(-1)?.match(/-?[\d.]+/)?.[0];
  const peak = text.match(/Peak:\s+(-?[\d.inf]+) dBFS/g)?.at(-1)?.match(/-?[\d.]+|-inf/)?.[0];
  if (integrated === undefined) throw new Error(`Could not measure loudness of ${file}`);
  return { lufs: Number(integrated), peak: peak === "-inf" ? -Infinity : Number(peak) };
}
/** Mean level of one channel (c0 left, c1 right) in dB, optionally for a section. */
export function channelLevel(file, channel, start = 0, length = 0) {
  const section = length > 0 ? `atrim=${start}:${start + length},` : "";
  return Number(analyse(file, `${section}pan=mono|c0=${channel},volumedetect`).match(/mean_volume: (-?[\d.]+) dB/)?.[1] ?? -91);
}
/**
 * Cameras often record the lav on one channel only, which plays the voice in one ear. Returns a pan that puts the
 * voice in both ears: the live channel copied to left and right, or a balanced downmix when both carry signal.
 */
export function centerVoice(file) {
  if (probe(file).channels === 1) return "pan=stereo|c0=c0|c1=c0";
  const [l, r] = [channelLevel(file, "c0"), channelLevel(file, "c1")];
  if (l - r > 12) return "pan=stereo|c0=c0|c1=c0";
  if (r - l > 12) return "pan=stereo|c0=c1|c1=c1";
  return "pan=stereo|c0=0.5*c0+0.5*c1|c1=0.5*c0+0.5*c1";
}
