// Measures the mix, since nobody here can listen to it: integrated loudness about -14 LUFS, true peak at or under
// -1 dBFS, and the same level in both ears for every shot. Usage: node scripts/audit/sound.mjs
import { join } from "node:path";
import { SHOTS } from "../../edit/timeline.js";
import { OUT } from "../lib/config.mjs";
import { channelLevel, loudness } from "../lib/ffmpeg.mjs";

const mix = join(OUT, "mix.wav");
const { lufs, peak } = loudness(mix);
const problems = [];
if (Math.abs(lufs + 14) > 1) problems.push(`loudness ${lufs.toFixed(1)} LUFS (want -14)`);
if (peak > -1) problems.push(`true peak ${peak.toFixed(1)} dBFS (want ≤ -1)`);
for (const shot of SHOTS) {
  const [l, r] = [channelLevel(mix, "c0", shot.at, shot.len), channelLevel(mix, "c1", shot.at, shot.len)];
  const ok = Math.abs(l - r) <= 1;
  if (!ok) problems.push(`${shot.id}: left ${l.toFixed(1)} dB, right ${r.toFixed(1)} dB`);
  console.log(`${shot.id}: L ${l.toFixed(1)} dB, R ${r.toFixed(1)} dB${ok ? "" : "  UNEVEN"}`);
}
console.log(`mix: ${lufs.toFixed(1)} LUFS, true peak ${peak.toFixed(1)} dBFS${problems.length ? `\nproblems: ${problems.join("; ")}` : ", all checks pass"}`);
if (problems.length) process.exit(1);
