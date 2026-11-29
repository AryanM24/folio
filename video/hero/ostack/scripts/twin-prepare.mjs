import { existsSync, mkdtempSync, readFileSync, rmSync, statSync } from "node:fs";
import { join, resolve } from "node:path";
import { spawnSync } from "node:child_process";
import { atomicJson, digest, ensure, safeId } from "./ugc-state.mjs";
import { ingestFile, probeMedia } from "./ugc-media.mjs";

export const twinFile = (root, id) => join(root, "ugc", "twins", `${safeId(id)}.json`);

/** Prepare a user's attachment locally. This neither trains a model nor sends bytes anywhere. */
export function prepareTwin(root, project, options, tools = {}) {
  const id = safeId(options.id ?? "presenter");
  ensure(id.length <= 40, "TWIN_ID", "Twin IDs must be at most 40 characters.");
  const file = resolve(options.video ?? "");
  ensure(options.video && statSync(file).isFile(), "TWIN_VIDEO", "Supply the attached talking video with --video FILE.");
  ensure(statSync(file).size > 0 && statSync(file).size <= 256 * 1024 * 1024, "TWIN_SIZE", "The attached video must be at most 256 MiB.");
  const name = options.name?.trim();
  ensure(name && name.length <= 100 && !/[\x00-\x1f\x7f/\\]/.test(name), "TWIN_NAME", "Supply a name up to 100 characters without slashes or control characters.");
  const hash = digest(readFileSync(file)), statePath = twinFile(root, id);
  if (existsSync(statePath)) {
    const prior = JSON.parse(readFileSync(statePath, "utf8"));
    ensure(prior.schemaVersion === 1 && prior.source.sha256 === hash && prior.name === name,
      "TWIN_CHANGED", "This twin already has a different recording or name. Use another --id to keep the existing twin.");
    for (const asset of [prior.source, prior.portrait, prior.voiceSample])
      ensure(digest(readFileSync(join(root, asset.path))) === asset.sha256, "TWIN_ASSET_CHANGED", "A prepared twin file changed. Restore its accepted bytes before resuming.");
    return prior;
  }
  const probe = tools.probe ?? probeMedia;
  const source = ingestFile(root, project, file, { id: `tw-${id}-source`, role: "actor", probe });
  const info = probe(join(root, source.path));
  ensure(info.verification === "probed" && info.videoCodec && info.audioCodec && info.width > 0 && info.height > 0,
    "TWIN_STREAMS", "The attachment must contain readable video and spoken audio. Install ffprobe if needed.");
  ensure(Number.isFinite(info.duration) && info.duration > 0 && info.duration <= 600,
    "TWIN_DURATION", "Use a talking recording of at most ten minutes. Provider-specific recording limits are checked before cloning.");
  const portraitAt = Number(options["portrait-at"] ?? Math.min(1, info.duration / 2));
  ensure(Number.isFinite(portraitAt) && portraitAt >= 0 && portraitAt < info.duration,
    "TWIN_PORTRAIT_TIME", "The portrait timestamp must be inside the recording.");
  const temporary = mkdtempSync(join(root, "ugc", ".twin-prepare-"));
  const run = tools.run ?? ((args) => {
    const result = spawnSync(process.env.FFMPEG ?? "ffmpeg", args, { encoding: "utf8", timeout: 120_000, maxBuffer: 1024 * 1024 });
    ensure(!result.error && result.status === 0, "TWIN_EXTRACTION", "Local media extraction failed. Check ffmpeg and retry; no provider request was submitted.");
  });
  try {
    const portraitPath = join(temporary, "portrait.jpg"), voicePath = join(temporary, "voice.wav");
    const input = join(root, source.path);
    run(["-nostdin", "-v", "error", "-n", "-ss", String(portraitAt), "-i", input, "-map", "0:v:0", "-frames:v", "1",
      "-vf", "scale=1920:1920:force_original_aspect_ratio=decrease", "-threads", "2", "-map_metadata", "-1", portraitPath]);
    run(["-nostdin", "-v", "error", "-n", "-i", input, "-map", "0:a:0", "-vn", "-ac", "1", "-ar", "24000",
      "-c:a", "pcm_s16le", "-threads", "2", "-map_metadata", "-1", voicePath]);
    const portrait = ingestFile(root, project, portraitPath, { id: `tw-${id}-portrait`, role: "reference", probe });
    const voiceSample = ingestFile(root, project, voicePath, { id: `tw-${id}-voice`, role: "voice", probe });
    ensure(digest(readFileSync(input)) === hash, "TWIN_SOURCE_CHANGED", "The recording changed during preparation. Restore it before proceeding.");
    const twin = { schemaVersion: 1, localId: id, name, status: "prepared", source, portrait, voiceSample,
      inspection: { durationSeconds: info.duration, portraitAtSeconds: portraitAt, singleSpeaker: "unverified", consent: "unverified" },
      uploads: {}, avatarReferenceId: null, createdAt: new Date().toISOString() };
    atomicJson(statePath, twin);
    return twin;
  } finally { rmSync(temporary, { recursive: true, force: true }); }
}

export function twinSummary(twin) {
  return { id: twin.avatarReferenceId ?? twin.localId, localId: twin.localId, name: twin.name, status: twin.status,
    trained: false, sourceSha256: twin.source.sha256, durationSeconds: twin.inspection.durationSeconds,
    files: [twin.source, twin.portrait, twin.voiceSample].map(({ path, mime, bytes, sha256 }) => ({ path, mime, bytes, sha256 })),
    mediaIds: Object.fromEntries(Object.entries(twin.uploads).map(([role, data]) => [role, data.id])),
    next: twin.avatarReferenceId ? "Use the saved O11 avatar reference with a compatible provider. Check consent, account and training readiness before rendering." : "Review the portrait and recording, then create the reusable O11 reference." };
}
