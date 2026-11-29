import { readFileSync } from "node:fs";
import { join } from "node:path";
import { atomicJson, digest, ensure } from "./ugc-state.mjs";
import { generate, resumeStage } from "./ugc-wallet.mjs";
import { twinFile } from "./twin-prepare.mjs";

const native = (operation) => `o11:o11:o11.${operation}`;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Native, zero-wallet-cost operations still use the saved invocation journal and account/card checks. */
async function operation(root, project, stage, name, body, cli) {
  const inputPath = join(root, "ugc", `${stage}-native.json`);
  atomicJson(inputPath, { body });
  const result = await generate(root, project, { stage, tool: native(name), input: inputPath,
    "approve-max-micros": "0", "result-kind": "data", "credential-mode": "platform" }, cli);
  const deadline = Date.now() + 60_000;
  while (result.state === "pending" && Date.now() < deadline) {
    await resumeStage(root, project, result, cli);
    if (result.state === "pending") await new Promise(resolve => setTimeout(resolve, 200));
  }
  ensure(result.state === "succeeded" && result.dataPath, "TWIN_PENDING", "A saved native operation is incomplete. Run create again to resume it; do not replace the twin ID.");
  return JSON.parse(readFileSync(join(root, result.dataPath), "utf8"));
}

export async function uploadTwin(root, project, twin, dependencies = {}) {
  ensure(project.wallet.card && project.wallet.origin, "TWIN_ACCOUNT", "Use the connected wallet's explicit card and HTTPS origin when initializing this project.");
  const origin = new URL(project.wallet.origin);
  ensure(origin.protocol === "https:" && !origin.username && !origin.password && origin.pathname === "/" && !origin.search && !origin.hash,
    "TWIN_ORIGIN", "Use the connected wallet's HTTPS origin without a path or embedded credentials.");
  const account = { card: project.wallet.card, profile: project.wallet.profile, origin: origin.origin };
  ensure(!twin.wallet || JSON.stringify(twin.wallet) === JSON.stringify(account), "TWIN_ACCOUNT_CHANGED", "This twin belongs to another saved wallet profile, card or origin. Resume with its original account.");
  twin.wallet = account;
  const save = () => atomicJson(twinFile(root, twin.localId), twin);
  save();
  const invoke = dependencies.operation ?? ((stage, name, body) => operation(root, project, stage, name, body, dependencies.cli));
  const fetchImpl = dependencies.fetch ?? fetch;
  const refresh = Math.floor((dependencies.now?.() ?? Date.now()) / 300_000).toString(36);
  for (const [role, asset] of [["source", twin.source], ["portrait", twin.portrait], ["voice", twin.voiceSample]]) {
    const bytes = readFileSync(join(root, asset.path));
    ensure(bytes.length === asset.bytes && digest(bytes) === asset.sha256, "TWIN_ASSET_CHANGED", "Prepared media changed. Restore the accepted bytes before uploading.");
    const stage = `tw-${twin.localId}-${role}`;
    let saved = twin.uploads[role];
    if (!saved) {
      const reserved = await invoke(`${stage}-start`, "media.upload.create", {
        name: `${twin.name}-${role}${role === "voice" ? ".wav" : role === "portrait" ? ".jpg" : asset.mime === "video/webm" ? ".webm" : ".mp4"}`,
        sizeBytes: bytes.length, contentType: asset.mime, sha256: asset.sha256,
      });
      ensure(uuid.test(reserved.id), "TWIN_UPLOAD_ID", "The native upload returned no saved media ID. Recover the saved invocation before retrying.");
      twin.uploads[role] = saved = { id: reserved.id, sha256: asset.sha256 };
      save();
    }
    let upload = await invoke(`${stage}-resolve-${refresh}`, "media.resolve", { id: saved.id });
    ensure(upload.id === saved.id && upload.sizeBytes === bytes.length && upload.contentType === asset.mime,
      "TWIN_UPLOAD_CHANGED", "The saved upload does not match this twin's recording.");
    if (upload.status !== "ready") {
      ensure(upload.status === "uploading" && upload.partSizeBytes === 4 * 1024 * 1024 && Array.isArray(upload.parts)
        && upload.parts.length === Math.ceil(bytes.length / upload.partSizeBytes), "TWIN_UPLOAD_STATE", "The saved upload is unavailable or expired. Preserve its ID and resolve that state before starting another upload.");
      for (let index = 0; index < upload.parts.length; index++) {
        const part = upload.parts[index], chunk = bytes.subarray(index * upload.partSizeBytes, (index + 1) * upload.partSizeBytes);
        ensure(part.index === index && part.sizeBytes === chunk.length, "TWIN_UPLOAD_PART", "The native upload part boundaries changed.");
        if (part.status === "ready") continue;
        const target = new URL(part.uploadUrl);
        ensure(target.origin === origin.origin && target.pathname === `/api/media-inputs/${saved.id}/parts/${index}`
          && !target.username && !target.password && !target.hash && [...target.searchParams.keys()].sort().join(",") === "e,s",
        "TWIN_UPLOAD_TARGET", "The part URL is outside the connected wallet's exact signed upload route.");
        const response = await fetchImpl(target.href, { method: "PUT", redirect: "error", signal: AbortSignal.timeout(90_000),
          headers: { "Content-Type": "application/octet-stream", "X-Content-SHA256": digest(chunk) }, body: chunk });
        await response.body?.cancel();
        ensure(response.ok, "TWIN_UPLOAD_INTERRUPTED", `A video upload part returned HTTP ${response.status}. Run create again to resume the saved upload.`);
      }
      upload = await invoke(`${stage}-complete`, "media.upload.complete", { id: saved.id });
    }
    ensure(upload.id === saved.id && upload.status === "ready" && upload.sha256 === asset.sha256,
      "TWIN_UPLOAD_CHECKSUM", "The saved media is not ready with the expected checksum. Preserve its ID and retry completion.");
    saved.status = "ready";
    save();
  }
  if (!twin.avatarReferenceId) {
    const reference = await invoke(`tw-${twin.localId}-save`, "avatar.create", {
      name: twin.name, media_ids: [twin.uploads.source.id, twin.uploads.portrait.id, twin.uploads.voice.id],
    });
    ensure(uuid.test(reference.avatar_id), "TWIN_REFERENCE_ID", "The native avatar save returned no reusable reference ID. Resume its saved invocation.");
    twin.avatarReferenceId = reference.avatar_id;
  }
  twin.status = "reference_ready";
  save();
  return twin;
}
