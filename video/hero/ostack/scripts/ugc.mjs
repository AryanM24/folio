#!/usr/bin/env node
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { initialize, readProject, withProject, projectRoot, budget, micros, ensure, saveProject, readJson, UgcError } from "./ugc-state.mjs";
import { ingestFile } from "./ugc-media.mjs";
import { generate, resumeStage, attachStage } from "./ugc-wallet.mjs";
import { saveCaptions, compileShots, removeCaptions } from "./ugc-timeline.mjs";

export function argumentsFor(args) {
  const [command, directory, ...rest] = args;
  const options = {};
  for (let index = 0; index < rest.length; index += 2) {
    ensure(rest[index].startsWith("--") && rest[index + 1] !== undefined && !rest[index + 1].startsWith("--"), "ARGUMENTS", "Options use --name VALUE.");
    options[rest[index].slice(2)] = rest[index + 1];
  }
  return { command, root: projectRoot(directory), options };
}
export function summary(project) {
  return { schemaVersion: project.schemaVersion, id: project.id, runId: project.runId, mode: project.mode, revision: project.revision,
    wallet: { profile: project.wallet.profile, card: project.wallet.card, origin: project.wallet.origin }, budget: { ...budget(project), scope: "Tracked project receipts only. O11 also enforces the shared run ceiling across other calls." },
    assets: Object.values(project.assets), stages: Object.values(project.stages).map(({ id, toolId, state, remoteState, invocationId, billedMicros, reservedMicros, assetIds, stale, requestHash, errorCode, credentialMode, connectionId, resultKind, dataPath }) =>
      ({ id, toolId, state, remoteState, invocationId, billedMicros, reservedMicros, assetIds, stale, requestHash, errorCode, credentialMode, connectionId, resultKind, dataPath })),
    captions: project.captions ?? null, shotPlan: project.shotPlan ?? null };
}
export async function main(args) {
  if (!args.length || args[0] === "--help") return { commands: [
    "init PROJECT --mode talking-head|template-remake|react [--budget-micros N] [--cli PATH] [--profile NAME] [--card ID]",
    "budget PROJECT --approved-micros N",
    "ingest PROJECT --id ID --role reference|actor|voice|music --file FILE",
    "plan PROJECT", "status PROJECT",
    "generate PROJECT --stage ID --tool TOOL_ID --input JSON_FILE [--depends-on ID,ID] [--quote-max-micros N] [--approve-max-micros N] [--credential-mode customer --connection ID] [--result-kind media|data]",
    "resume PROJECT [--stage ID]", "attach PROJECT --stage ID --invocation ID [--result-kind media|data]", "captions PROJECT --file JSON_FILE [--asset ID] [--shot ID]", "shots PROJECT --file JSON_FILE", "captions-remove PROJECT --shot ID|global",
  ], note: "Without --approve-max-micros, generate only inspects and quotes. Money is integer USD micros. Existing O11 CLI credentials are reused." };
  const { command, root, options } = argumentsFor(args);
  ensure(args[1], "PROJECT_PATH", "Pass the project directory after the command.");
  if (command === "init") return summary(initialize(root, options));
  if (command === "status" || command === "plan") return summary(readProject(root));
  return withProject(root, async (project) => {
    if (command === "budget") {
      const limit = micros(options["approved-micros"], "Approved project budget"), current = budget(project);
      ensure(limit >= BigInt(current.spentMicros) + BigInt(current.heldMicros), "PROJECT_BUDGET", "The new ceiling is below settled spend plus outstanding holds.");
      project.budgetMicros = String(limit); saveProject(root, project, "budget_approved", { budgetMicros: String(limit) });
    } else if (command === "ingest") {
      ensure(options.file && options.id, "INGEST_INPUT", "ingest needs --file and --id.");
      ingestFile(root, project, options.file, { id: options.id, role: options.role ?? "reference" });
    } else if (command === "generate") await generate(root, project, options);
    else if (command === "attach") await attachStage(root, project, options);
    else if (command === "resume") {
      const stages = options.stage ? [project.stages[options.stage]] : Object.values(project.stages).filter((stage) => ["submitting", "unknown", "pending", "download_failed", "awaiting_approval"].includes(stage.state));
      for (const stage of stages) await resumeStage(root, project, stage);
    } else if (command === "captions-remove") removeCaptions(root, project, options);
    else if (command === "captions") {
      ensure(options.file, "CAPTION_INPUT", "captions needs --file JSON_FILE.");
      saveCaptions(root, project, readJson(resolve(options.file)), options);
    } else if (command === "shots") {
      ensure(options.file, "SHOT_INPUT", "shots needs --file JSON_FILE.");
      compileShots(root, project, readJson(resolve(options.file)));
    } else throw new UgcError("UNKNOWN_COMMAND", `Unknown UGC command: ${command}`);
    return summary(project);
  });
}
if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  main(process.argv.slice(2)).then((result) => console.log(JSON.stringify(result, null, 2))).catch((error) => {
    const message = error.message?.replace(/https?:\/\/\S+/g, "[URL redacted]") ?? "UGC operation failed.";
    console.error(JSON.stringify({ error: { code: error.code ?? "UGC_ERROR", message } })); process.exitCode = 1;
  });
}
