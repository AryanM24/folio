import { spawn } from "node:child_process";
import { readFileSync, existsSync } from "node:fs";
import path, { join, resolve } from "node:path";
import { atomicJson, ensure, safeId, requestHash, micros, budget, pendingStates, saveProject, invalidate, UgcError } from "./ugc-state.mjs";
import { collectMedia } from "./ugc-media.mjs";

// Whether `file` resolves to a path strictly inside `folder`, with the platform's own separators and drive letters.
export function insideFolder(folder, file, paths = path) {
  const relative = paths.relative(paths.resolve(folder), paths.resolve(folder, file));
  return relative !== "" && relative !== ".." && !relative.startsWith(`..${paths.sep}`) && !paths.isAbsolute(relative);
}
export async function walletCli(root, project, args) {
  const prefix = [...(project.wallet.profile ? ["--profile", project.wallet.profile] : []), ...(project.wallet.card ? ["--card", project.wallet.card] : [])];
  return new Promise((ok, fail) => {
    const child = spawn(project.wallet.cli, [...prefix, ...args], { cwd: join(root, "ugc", "receipts"), env: process.env, stdio: ["ignore", "pipe", "pipe"] });
    let stdout = "", stderr = "", expired = false;
    const timer = setTimeout(() => { expired = true; child.kill("SIGTERM"); }, 75_000);
    child.stdout.on("data", (bytes) => { stdout += bytes; if (stdout.length > 16 * 1024 * 1024) child.kill("SIGTERM"); });
    child.stderr.on("data", (bytes) => { if (stderr.length < 4096) stderr += bytes; });
    child.on("error", () => { clearTimeout(timer); fail(new UgcError("WALLET_CLI_UNAVAILABLE", "Cannot launch the saved O11 CLI. Reconnect it separately; this helper does not create credentials.")); });
    child.on("close", (code) => {
      clearTimeout(timer);
      if (expired) return fail(new UgcError("WALLET_TRANSPORT_UNKNOWN", "O11 CLI timed out. Resume the saved stage; do not create a replacement stage to retry."));
      let result;
      try { result = JSON.parse(stdout); } catch { const code = /\(([A-Z_]+)\)/.exec(stderr)?.[1]; return fail(new UgcError(code ?? "WALLET_RESPONSE", code ? `O11 refused the operation (${code}). Review the input and published cost bound; the saved intent remains available.` : "O11 CLI did not return JSON. The saved invocation intent remains available.")); }
      if (code && !(result?.id && result?.state)) return fail(new UgcError(result?.error?.code ?? "WALLET_ERROR", result?.error?.message ?? "O11 refused this operation. No alternative account was selected."));
      if (result.outputFile?.saved && result.outputFile.path) {
        const receipts = resolve(root, "ugc", "receipts"), file = resolve(receipts, result.outputFile.path);
        ensure(insideFolder(receipts, result.outputFile.path), "WALLET_OUTPUT_PATH", "The CLI result file must stay inside the receipt directory.");
        result.result = JSON.parse(readFileSync(file, "utf8"));
      }
      ok(result);
    });
  });
}
export function applyReceipt(root, project, stage, receipt) {
  ensure(typeof receipt.id === "string" && typeof receipt.state === "string", "INVALID_RECEIPT", "O11 returned no invocation identity/state. Preserve the intent before retrying.");
  ensure(!stage.invocationId || stage.invocationId === receipt.id, "RECEIPT_ID", "The receipt belongs to another invocation.");
  ensure(!project.wallet.card || !receipt.cardId || project.wallet.card === receipt.cardId, "CARD_CHANGED", "The receipt belongs to another card. Use the original card.");
  const account = receipt.executionAccount ?? receipt.request;
  if (account && (stage.requestPath || stage.credentialMode)) {
    ensure(account.credentialMode === (stage.credentialMode ?? "platform") && account.connectionId === stage.connectionId,
      "RECEIPT_ACCOUNT", "The receipt belongs to another execution account. Preserve the saved request and reconcile the invocation.");
  }
  if (receipt.cardId) project.wallet.card = receipt.cardId;
  stage.invocationId = receipt.id;
  stage.receiptPath = `ugc/receipts/${safeId(stage.id)}-${stage.requestHash.slice(0, 12)}.json`;
  stage.remoteState = receipt.state;
  stage.billedMicros = receipt.billedMicros == null ? null : String(receipt.billedMicros);
  stage.reservedMicros = ["queued", "executing", "waiting", "unknown"].includes(receipt.state) ? String(receipt.reservedMicros ?? stage.maxCostMicros) : "0";
  stage.state = receipt.state === "succeeded" ? "succeeded" : ["queued", "executing", "waiting"].includes(receipt.state) ? "pending" : receipt.state;
  stage.errorCode = receipt.error?.code ?? null;
  atomicJson(join(root, stage.receiptPath), receipt);
  saveProject(root, project, "receipt", { stage: stage.id, invocationId: receipt.id, state: stage.state, billedMicros: stage.billedMicros, reservedMicros: stage.reservedMicros });
}
function dependencies(project, ids) {
  return ids.map((id) => {
    safeId(id);
    const stage = project.stages[id], asset = project.assets[id];
    ensure(asset || stage && stage.state === "succeeded" && !stage.stale, "DEPENDENCY_NOT_READY", `Dependency ${id} is absent, stale or incomplete.`);
    return [id, asset?.sha256 ?? stage.requestHash];
  });
}
export async function generate(root, project, options, cli = walletCli) {
  const id = safeId(options.stage), tool = options.tool;
  ensure(typeof tool === "string" && tool.length > 0 && options.input, "GENERATION_INPUT", "generate needs --stage, --tool and --input JSON_FILE.");
  const input = JSON.parse(readFileSync(resolve(options.input), "utf8"));
  const previous = project.stages[id];
  ensure(!previous?.invocationId || previous.requestPath, "ATTACHED_STAGE", "This stage adopts an existing invocation. Resume it, or use a new stage ID for a new generation.");
  const credentialMode = options["credential-mode"] ?? previous?.credentialMode ?? "platform";
  const connectionId = options.connection ?? (credentialMode === "customer" ? previous?.connectionId : undefined);
  ensure(["platform", "customer"].includes(credentialMode), "CREDENTIAL_MODE", "Use --credential-mode platform or customer.");
  ensure(credentialMode === "customer" ? typeof connectionId === "string" && connectionId.length > 0 : !connectionId,
    "CONNECTION_REQUIRED", "Customer mode needs an explicit --connection ID; platform mode must omit it.");
  const resultKind = options["result-kind"] ?? project.stages[id]?.resultKind ?? "media";
  ensure(["media", "data"].includes(resultKind), "RESULT_KIND", "Use --result-kind media or data.");
  const account = credentialMode === "customer" ? { credentialMode, connectionId } : {};
  const collection = resultKind === "data" ? { resultKind } : {};
  const dependsOn = options["depends-on"] === undefined ? previous?.dependsOn ?? [] : options["depends-on"].split(",").filter(Boolean);
  ensure(!dependsOn.includes(id), "DEPENDENCY_CYCLE", "A stage cannot depend on itself.");
  const reaches = (dependency, seen = new Set()) => {
    if (dependency === id) return true;
    if (seen.has(dependency)) return false;
    seen.add(dependency);
    return (project.stages[dependency]?.dependsOn ?? []).some((item) => reaches(item, seen));
  };
  ensure(!dependsOn.some((dependency) => reaches(dependency)), "DEPENDENCY_CYCLE", "The stage dependency graph would contain a cycle.");
  const hash = requestHash({ tool, input, profile: project.wallet.profile, card: project.wallet.card, origin: project.wallet.origin, ...account, dependsOn: dependencies(project, dependsOn) });
  let stage = project.stages[id];
  ensure(!stage || stage.requestHash !== hash || (stage.resultKind ?? "media") === resultKind, "RESULT_KIND_CHANGED", "Attach this stage to its existing invocation with --result-kind data to change collection without another generation.");
  const historical = project.history.findLast((item) => item.id === id && item.requestHash === hash && item.invocationId);
  ensure(!historical || options["result-kind"] === undefined || (historical.resultKind ?? "media") === resultKind,
    "RESULT_KIND_CHANGED", "Restore this stage with its original result kind, then attach its saved invocation to change collection.");
  if (stage?.requestHash === hash && stage.state === "succeeded" && !stage.stale) return stage;
  if (stage?.requestHash === hash && (stage.invocationId || pendingStates.has(stage.state))) {
    if (stage.stale) { stage.stale = false; saveProject(root, project, "stage_dependencies_restored", { stage: id, requestHash: hash }); }
    return resumeStage(root, project, stage, cli);
  }
  if (stage && stage.requestHash !== hash) {
    ensure(!pendingStates.has(stage.state), "STAGE_BUSY", "This stage has an unsettled invocation. Resume it before changing its input.");
    invalidate(root, project, id); project.history.push({ ...stage });
  }
  if (historical) {
    stage = { ...historical, stale: false, revision: project.revision };
    project.stages[id] = stage;
    saveProject(root, project, "stage_restored", { stage: id, invocationId: stage.invocationId, requestHash: hash });
    return resumeStage(root, project, stage, cli);
  }
  const inspected = await cli(root, project, ["inspect", tool, "--detailed"]);
  ensure(!inspected.recurring, "RECURRING_UNSUPPORTED", "UGC stages do not authorize recurring services.");
  const inputPath = join(root, "ugc", `${id}-${hash.slice(0, 12)}-input.json`);
  atomicJson(inputPath, input);
  stage = { id, toolId: tool, requestHash: hash, dependsOn, revision: project.revision, state: "planned", inputPath,
    ...account, ...collection, billedMicros: null, reservedMicros: "0", createdAt: new Date().toISOString(), assetIds: [] };
  project.stages[id] = stage;
  saveProject(root, project, "planned", { stage: id, toolId: tool, requestHash: hash });
  const cap = options["approve-max-micros"];
  if (cap !== undefined) micros(cap, "Approved maximum");
  const quoteCap = cap ?? options["quote-max-micros"];
  if (quoteCap !== undefined) micros(quoteCap, "Quote maximum");
  const quote = await cli(root, project, ["quote", tool, "--input", inputPath, ...(credentialMode === "customer" ? ["--credential-mode", credentialMode, "--connection", connectionId] : []), ...(quoteCap !== undefined ? ["--max-cost-micros", quoteCap] : [])]);
  stage.quote = quote; stage.state = "quoted";
  saveProject(root, project, "quoted", { stage: id, estimatedMicros: quote.estimatedMicros ?? null });
  if (cap === undefined) return stage;
  ensure(project.wallet.card, "CARD_REQUIRED", "Paid generation needs an explicit card saved at init or verified by attaching a receipt. The helper never selects a default account for submission.");
  const maximum = micros(cap), remaining = BigInt(budget(project).remainingMicros);
  ensure(maximum <= remaining, "PROJECT_BUDGET", "The stage maximum exceeds the remaining project budget, including holds.");
  ensure(quote.estimatedMicros != null && micros(String(quote.estimatedMicros)) <= maximum, "QUOTE_EXCEEDS_MAXIMUM", "The quote is missing an estimate or exceeds this stage's approved maximum.");
  const request = { toolId: tool, input, runId: project.runId, runMaxMicros: project.budgetMicros,
    maxCostMicros: cap, idempotencyKey: `ugc:${project.id}:${id}:${hash}`, credentialMode, ...(connectionId ? { connectionId } : {}),
    allowWrite: inspected.effect === "write", acceptRecurring: false, ...(quote.quoteContext ? { quoteContext: quote.quoteContext } : {}) };
  stage.requestPath = join(root, "ugc", `${id}-${hash.slice(0, 12)}-invoke.json`);
  stage.maxCostMicros = cap; stage.reservedMicros = cap; stage.state = "submitting";
  atomicJson(stage.requestPath, request);
  saveProject(root, project, "submission_intent", { stage: id, requestHash: hash, maxCostMicros: cap });
  try {
    const receipt = await cli(root, project, ["invoke", "--input", stage.requestPath]);
    applyReceipt(root, project, stage, receipt);
    if (receipt.state === "succeeded") await collectMedia(root, project, stage, receipt);
  } catch (error) {
    if (!stage.invocationId) { stage.state = "unknown"; stage.errorCode = error.code ?? "SUBMISSION_UNKNOWN"; saveProject(root, project, "submission_unknown", { stage: id, code: stage.errorCode }); }
    throw error;
  }
  return stage;
}
export async function resumeStage(root, project, stage, cli = walletCli, collectionOptions = {}) {
  ensure(stage && !stage.stale, "STAGE_MISSING", "The selected stage is absent or stale. Plan its current inputs first.");
  if (!stage.invocationId) {
    const historical = project.history.findLast((item) => item.id === stage.id && item.requestHash === stage.requestHash && item.invocationId);
    if (historical) {
      stage.invocationId = historical.invocationId;
      stage.reconciledFromHistory = true;
      saveProject(root, project, "submission_reconciled", { stage: stage.id, invocationId: stage.invocationId, attemptedRequestPath: stage.requestPath });
    } else {
      ensure(["submitting", "unknown"].includes(stage.state) && stage.requestPath && existsSync(stage.requestPath), "NO_INVOCATION", "This stage was not submitted. Generate it with input and an approved maximum.");
      // Replays the identical saved request, with its original idempotency key and cost bound.
      applyReceipt(root, project, stage, await cli(root, project, ["invoke", "--input", stage.requestPath]));
    }
  }
  const receipt = await cli(root, project, ["status", stage.invocationId, "--wait", "25", "--detailed"]);
  applyReceipt(root, project, stage, receipt);
  if (receipt.state === "succeeded") await collectMedia(root, project, stage, receipt, collectionOptions);
  return stage;
}
export async function attachStage(root, project, options, cli = walletCli, collectionOptions = {}) {
  const id = safeId(options.stage);
  ensure(options.invocation, "INVOCATION_REQUIRED", "attach needs an existing --invocation ID; it never creates a generation.");
  const prior = project.stages[id];
  const resultKind = options["result-kind"] ?? prior?.resultKind ?? "media";
  ensure(["media", "data"].includes(resultKind), "RESULT_KIND", "Use --result-kind media or data.");
  ensure(!prior || prior.invocationId === options.invocation, "STAGE_EXISTS", "Use a different stage ID or resume the existing stage.");
  const tracked = [...Object.values(project.stages), ...project.history].find((stage) => stage.invocationId === options.invocation && stage.id !== id);
  ensure(!tracked, "INVOCATION_TRACKED", `This invocation is already tracked by stage ${tracked?.id}. Resume or attach that stage instead.`);
  const receipt = await cli(root, project, ["status", options.invocation, "--detailed"]);
  const account = receipt.executionAccount ?? receipt.request;
  const stage = prior ?? { id, toolId: receipt.toolId, requestHash: requestHash({ invocationId: receipt.id }), dependsOn: [],
    revision: project.revision, attached: true, ...(account ? { credentialMode: account.credentialMode, connectionId: account.connectionId } : {}), maxCostMicros: String(receipt.reservedMicros ?? "0"), createdAt: new Date().toISOString(), assetIds: [] };
  stage.resultKind = resultKind;
  applyReceipt(root, project, stage, receipt);
  project.stages[id] = stage;
  saveProject(root, project, "invocation_attached", { stage: id, invocationId: receipt.id });
  if (receipt.state === "succeeded") await collectMedia(root, project, stage, receipt, collectionOptions);
  return stage;
}
