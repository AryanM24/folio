import { readFileSync, writeFileSync, mkdirSync, existsSync } from "node:fs";
import { join, relative, resolve } from "node:path";
import { spawnSync } from "node:child_process";
import { ensure, safeId, digest, saveProject, UgcError, invalidate, atomicJson } from "./ugc-state.mjs";

const MAX_BYTES = 512 * 1024 * 1024;
export function mediaType(bytes) {
  // ISO-BMFF, by major brand as the wallet backend reads it (media/content-type.ts), so uploads declare the same type.
  if (bytes.subarray(4, 8).toString() === "ftyp") {
    const brand = bytes.subarray(8, 12).toString("latin1");
    return ["avif", "avis"].includes(brand) ? "image/avif" : ["M4A ", "M4B "].includes(brand) ? "audio/mp4" : brand === "qt  " ? "video/quicktime" : "video/mp4";
  }
  if (bytes.subarray(0, 4).toString() === "RIFF" && bytes.subarray(8, 12).toString() === "WAVE") return "audio/wav";
  if (bytes.subarray(0, 4).toString() === "RIFF" && bytes.subarray(8, 12).toString() === "WEBP") return "image/webp";
  if (bytes[0] === 0x89 && bytes.subarray(1, 4).toString() === "PNG") return "image/png";
  if (bytes[0] === 0xff && bytes[1] === 0xd8) return "image/jpeg";
  if (bytes.subarray(0, 3).toString() === "ID3" || bytes[0] === 0xff && (bytes[1] & 0xe0) === 0xe0) return "audio/mpeg";
  if (bytes.subarray(0, 4).toString() === "fLaC") return "audio/flac";
  if (bytes.subarray(0, 4).toString() === "OggS") return "audio/ogg";
  if (bytes.subarray(0, 4).equals(Buffer.from([0x1a, 0x45, 0xdf, 0xa3]))) return "video/webm";
  throw new UgcError("INVALID_MEDIA", "The file is not recognized media. HTML/error responses cannot become assets.");
}
const extensions = { "video/mp4": ".mp4", "video/quicktime": ".mov", "video/webm": ".webm", "audio/wav": ".wav", "audio/mpeg": ".mp3",
  "audio/flac": ".flac", "audio/ogg": ".ogg", "audio/mp4": ".m4a", "image/png": ".png", "image/jpeg": ".jpg", "image/webp": ".webp", "image/avif": ".avif" };
export function probeMedia(file) {
  const run = spawnSync(process.env.FFPROBE ?? "ffprobe", ["-v", "error", "-show_streams", "-show_format", "-of", "json", file], { encoding: "utf8", timeout: 30_000 });
  if (run.error?.code === "ENOENT") return { verification: "unprobed", reason: "ffprobe unavailable. Set FFPROBE before accepting media or compiling shots." };
  ensure(run.status === 0, "MEDIA_PROBE_FAILED", "ffprobe could not read this media. Keep the receipt and retry collection after fixing the media/tool.");
  let value;
  try { value = JSON.parse(run.stdout); } catch { throw new UgcError("MEDIA_PROBE_FAILED", "ffprobe returned invalid JSON."); }
  const video = value.streams?.find((stream) => stream.codec_type === "video");
  const audio = value.streams?.find((stream) => stream.codec_type === "audio");
  return { verification: "probed", duration: Number(value.format?.duration ?? video?.duration ?? audio?.duration ?? 0),
    videoDuration: video?.duration ? Number(video.duration) : null, audioDuration: audio?.duration ? Number(audio.duration) : null,
    width: video?.width ?? null, height: video?.height ?? null, frameRate: video?.avg_frame_rate ?? null,
    videoCodec: video?.codec_name ?? null, audioCodec: audio?.codec_name ?? null, audioChannels: audio?.channels ?? 0 };
}
export function ingestBytes(root, project, { id, role = "generated", bytes, sourceInvocation = null, probe = probeMedia }) {
  safeId(id);
  ensure(["reference", "actor", "voice", "music", "generated"].includes(role), "INVALID_ROLE", "Role must be reference, actor, voice, music or generated.");
  ensure(bytes.length > 0 && bytes.length <= MAX_BYTES, "MEDIA_SIZE", "An asset must contain bytes and be no larger than 512 MiB.");
  const mime = mediaType(bytes), hash = digest(bytes);
  ensure(!["voice", "music"].includes(role) || mime.startsWith("audio/"), "MEDIA_ROLE", "Voice and music assets must be audio.");
  const prior = project.assets[id];
  if (prior?.sha256 === hash) {
    ensure(existsSync(join(root, prior.path)) && digest(readFileSync(join(root, prior.path))) === hash, "ASSET_CHANGED", "Stored media is missing or changed. Restore the original asset before reusing it.");
    if (prior.probe?.verification !== "probed") { prior.probe = probe(join(root, prior.path)); saveProject(root, project, "asset_probed", { id }); }
    return prior;
  }
  if (prior) invalidate(root, project, id);
  const folder = mime.startsWith("video/") ? "clips" : mime.startsWith("audio/") ? "narration" : "assets";
  const file = join(root, "media", folder, `${id}-${hash.slice(0, 12)}${extensions[mime]}`);
  mkdirSync(resolve(file, ".."), { recursive: true });
  if (!existsSync(file)) writeFileSync(file, bytes, { mode: 0o600 });
  const asset = { id, role, path: relative(root, file), sha256: hash, bytes: bytes.length, mime,
    sourceInvocation, probe: probe(file), createdAt: new Date().toISOString() };
  project.assets[id] = asset;
  saveProject(root, project, "asset_ingested", { id, role, sha256: hash, bytes: bytes.length, sourceInvocation });
  return asset;
}
export function ingestFile(root, project, file, options = {}) {
  return ingestBytes(root, project, { ...options, bytes: readFileSync(resolve(file)) });
}
export function mediaUrls(result) {
  const listed = Array.isArray(result?.media) ? result.media.filter((item) => item.downloadUrl && item.state !== "expired").map((item) => item.downloadUrl) : [];
  if (listed.length) return listed;
  const direct = [result?.video_url, result?.audio_url, result?.url, result?.content?.video_url, result?.content?.url,
    result?.task?.content?.url, result?.audio?.download_link, result?.output?.video_url];
  const arrays = [Array.isArray(result) ? result : undefined, result?.output?.video_urls, result?.output?.image_urls, result?.images, result?.results, result?.urls];
  return [...direct, ...arrays.filter(Array.isArray).flatMap((items) => items.map((item) => typeof item === "string" ? item : item?.url))]
    .filter((value) => typeof value === "string" && value.startsWith("https://"));
}
export async function downloadMedia(url, fetchImpl = fetch) {
  const parsed = new URL(url);
  ensure(parsed.protocol === "https:" && !parsed.username && !parsed.password, "INVALID_MEDIA_URL", "Media needs an HTTPS URL without embedded credentials.");
  const response = await fetchImpl(url, { headers: { "User-Agent": "Mozilla/5.0 (compatible; ostack-ugc/1.0)", Accept: "video/*,audio/*,image/*,application/octet-stream" }, signal: AbortSignal.timeout(90_000) });
  ensure(response.ok, "DOWNLOAD_FAILED", `Media download returned HTTP ${response.status}. Resume collection; do not generate again.`);
  const declared = Number(response.headers.get("content-length") ?? 0);
  ensure(Number.isFinite(declared) && declared <= MAX_BYTES, "MEDIA_SIZE", "The download exceeds the 512 MiB asset limit.");
  const chunks = []; let length = 0;
  for await (const chunk of response.body) {
    length += chunk.length;
    ensure(length <= MAX_BYTES, "MEDIA_SIZE", "The download exceeded the 512 MiB asset limit.");
    chunks.push(chunk);
  }
  const bytes = Buffer.concat(chunks), detected = mediaType(bytes), announced = response.headers.get("content-type")?.split(";")[0].toLowerCase();
  ensure(!announced || announced === "application/octet-stream" || announced === detected || ["video/mp4", "video/quicktime"].includes(detected) && ["video/mp4", "video/quicktime"].includes(announced),
    "MEDIA_TYPE", "The download Content-Type disagrees with its bytes.");
  ensure(!declared || declared === bytes.length, "MEDIA_SIZE", "The download length differs from Content-Length. Retry collection.");
  return bytes;
}
export async function collectMedia(root, project, stage, receipt, options = {}) {
  const urls = mediaUrls(receipt.result);
  const assets = [];
  try {
    if (stage.resultKind === "data" || !urls.length && (Array.isArray(receipt.result?.words) || typeof receipt.result?.transcript === "string" || typeof receipt.result?.text === "string")) {
      ensure(receipt.result !== undefined && receipt.result !== null, "NO_DATA", "The completed call has no structured result. Inspect its saved receipt before retrying.");
      stage.dataPath = `ugc/receipts/${stage.id}-${stage.requestHash.slice(0, 12)}-data.json`;
      atomicJson(join(root, stage.dataPath), receipt.result); stage.state = "succeeded";
      saveProject(root, project, "data_collected", { stage: stage.id, invocationId: receipt.id, dataPath: stage.dataPath });
      return [];
    }
    ensure(urls.length > 0, "NO_MEDIA", "The completed call has no supported media URL. Inspect its saved receipt; no replacement was submitted.");
    for (let index = 0; index < urls.length; index++) {
      const id = stage.id.length > 65 ? `${stage.id.slice(0, 60)}-${stage.requestHash.slice(0, 8)}-${index + 1}` : `${stage.id}-${index + 1}`;
      if (stage.assetIds?.includes(id) && project.assets[id]?.sourceInvocation === receipt.id) {
        const asset = project.assets[id], file = join(root, asset.path);
        if (existsSync(file) && digest(readFileSync(file)) === asset.sha256) { assets.push(asset); continue; }
        stage.assetIds = stage.assetIds.filter((item) => item !== id);
        delete project.assets[id];
      }
      const bytes = await downloadMedia(urls[index], options.fetchImpl);
      assets.push(ingestBytes(root, project, { id, bytes, sourceInvocation: receipt.id, probe: options.probe }));
      stage.assetIds = assets.map((asset) => asset.id);
      saveProject(root, project, "media_collected", { stage: stage.id, invocationId: receipt.id, assetIds: stage.assetIds });
    }
    stage.state = "succeeded";
  } catch (error) {
    stage.state = "download_failed"; stage.errorCode = error.code ?? "DOWNLOAD_FAILED";
    saveProject(root, project, "collection_failed", { stage: stage.id, invocationId: receipt.id, code: stage.errorCode });
    throw error;
  }
  saveProject(root, project, "stage_completed", { stage: stage.id, invocationId: receipt.id, assetIds: stage.assetIds });
  return assets;
}
