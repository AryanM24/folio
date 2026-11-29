// Where the pipeline reads and writes, and the small helpers every script shares. Runs on Node 20+ or Bun.
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
// Source media (clips, narration, music, brand files, word timings). Never committed.
export const MEDIA = join(ROOT, "media");
// Everything generated. Never committed, always rebuilt from media/ and edit/.
export const OUT = join(ROOT, "output");
export const FF = process.env.FFMPEG ?? "ffmpeg";
// The installed Google Chrome (Playwright's "chrome" channel), or CHROME=<path>.
export const launchOptions = (extra = {}) => ({
  chromiumSandbox: true,
  ...(process.env.CHROME ? { executablePath: process.env.CHROME } : { channel: "chrome" }),
  args: ["--font-render-hinting=none", "--disable-lcd-text", "--hide-scrollbars"],
  ...extra,
});
export const arg = (name, fallback) => {
  const i = process.argv.indexOf(`--${name}`);
  return i >= 0 && process.argv[i + 1] !== undefined ? process.argv[i + 1] : fallback;
};
export const flag = (name) => process.argv.includes(`--${name}`);
export const pad = (n) => String(n).padStart(6, "0");
// ffmpeg wants exact rates: 23.976 is 24000/1001, not a rounded decimal.
export const rate = (fps) => [24, 25, 30, 48, 50, 60].map((n) => [n * 1000 / 1001, `${n * 1000}/1001`]).find(([v]) => Math.abs(v - fps) < 1e-6)?.[1] ?? String(fps);
export const fail = (message) => { console.error(message); process.exit(1); };
