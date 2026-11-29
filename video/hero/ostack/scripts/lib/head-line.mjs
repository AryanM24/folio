// The top of the speaker's head on every frame of a reel, in layout pixels, so glass can stay above it. Walks each
// column of the central band down from the top, following the background colour as it drifts (sky gradients, walls),
// and stops at the first abrupt change. The head line is the 3rd-highest column, so one stray pixel never moves it.
// A fixed line was wrong both ways: a real hairline moved between 564px and 664px.
import { spawnSync } from "node:child_process";
import { FF } from "./config.mjs";

export function headLines(framesDir, width, height) {
  const W = Math.round(width / 4), H = Math.round(height / 4), bytes = W * H * 3, X0 = Math.round(W * 0.26), X1 = Math.round(W * 0.74);
  const raw = spawnSync(FF, ["-v", "error", "-i", `${framesDir}/f%06d.jpg`, "-vf", `scale=${W}:${H}`, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], { maxBuffer: 2 ** 31 }).stdout;
  const lines = [];
  for (let o = 0; o + bytes <= raw.length; o += bytes) {
    const rgb = raw.subarray(o, o + bytes), tops = [];
    for (let x = X0; x < X1; x++) {
      const bg = [0, 0, 0];
      for (let y = 0; y < 3; y++) for (let c = 0; c < 3; c++) bg[c] += rgb[(y * W + x) * 3 + c] / 3;
      let hit = H, streak = 0;
      for (let y = 3; y < H; y++) {
        const i = (y * W + x) * 3, d = Math.abs(rgb[i] - bg[0]) + Math.abs(rgb[i + 1] - bg[1]) + Math.abs(rgb[i + 2] - bg[2]);
        if (d > 60) { if (++streak === 2) { hit = y - 1; break; } continue; }
        streak = 0;
        for (let c = 0; c < 3; c++) bg[c] = bg[c] * 0.8 + rgb[i + c] * 0.2;
      }
      tops.push(hit);
    }
    lines.push(tops.sort((a, b) => a - b)[2] * 4);
  }
  return lines;
}
