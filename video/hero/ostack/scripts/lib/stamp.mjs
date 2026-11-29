// What a footage extraction was made from. The renderer refuses frames made for a different edit or size.
import { FPS, SHOTS, WIDTH, HEIGHT } from "../../edit/timeline.js";
import { createHash } from "node:crypto";
import { closeSync, openSync, readSync } from "node:fs";
import { join } from "node:path";
import { MEDIA } from "./config.mjs";

function sourceHash(file) {
  const descriptor = openSync(join(MEDIA, "clips", file), "r");
  const hash = createHash("sha256");
  const buffer = Buffer.allocUnsafe(1024 * 1024);
  try {
    let count;
    while ((count = readSync(descriptor, buffer, 0, buffer.length, null)) > 0) hash.update(buffer.subarray(0, count));
    return hash.digest("hex");
  } finally {
    closeSync(descriptor);
  }
}

export const footageShots = () => SHOTS.filter((shot) => shot.kind === "clip" || (shot.kind === "end" && shot.file));
const shotStamp = (scale) => footageShots().map(({ id, file, ranges, len }) => ({
  id, file, sha256: sourceHash(file), ranges, len, fps: FPS, w: Math.round(WIDTH * scale), h: Math.round(HEIGHT * scale),
}));
// Video cutaways are extracted too, for the stretch they cover. Without any, the stamp is what it always was, so
// footage prepared before cutaways existed is still accepted.
export const footageStamp = (scale, cutaways = []) => {
  const clips = cutaways.filter((c) => c.video).map(({ index, file, at, end, mode, start, width, alpha }) => ({ index, file, at, end, mode, start, width, ...(alpha ? { alpha } : {}) }));
  return JSON.stringify(clips.length ? { shots: shotStamp(scale), cutaways: clips } : shotStamp(scale));
};
