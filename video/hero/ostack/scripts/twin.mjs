#!/usr/bin/env node
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { readFileSync } from "node:fs";
import { argumentsFor } from "./ugc.mjs";
import { ensure, withProject } from "./ugc-state.mjs";
import { prepareTwin, twinFile, twinSummary } from "./twin-prepare.mjs";
import { uploadTwin } from "./twin-upload.mjs";

export async function main(args) {
  if (!args.length || args[0] === "--help") return { commands: [
    "prepare PROJECT --video FILE --name NAME [--id ID] [--portrait-at SECONDS]",
    "create PROJECT --video FILE --name NAME [--id ID] [--portrait-at SECONDS]",
    "status PROJECT [--id ID]",
  ], note: "Prepare is local only. Create uploads the recording, portrait and voice sample and saves an O11 reference; it does not train a provider clone or authorize supplier charges. Follow the ostack-twin skill to provision and render." };
  const { command, root, options } = argumentsFor(args);
  ensure(args[1] && ["prepare", "create", "status"].includes(command), "TWIN_ARGUMENTS", "Use twin.mjs prepare, create or status with a project directory.");
  if (command === "status") return twinSummary(JSON.parse(readFileSync(twinFile(root, options.id ?? "presenter"), "utf8")));
  return withProject(root, async (project) => {
    const twin = prepareTwin(root, project, options);
    if (command === "create") await uploadTwin(root, project, twin);
    return twinSummary(twin);
  });
}
if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href)
  main(process.argv.slice(2)).then((result) => console.log(JSON.stringify(result, null, 2))).catch((error) => {
    console.error(JSON.stringify({ error: { code: error.code ?? "TWIN_ERROR", message: error.message?.replace(/https?:\/\/\S+/g, "[URL redacted]") ?? "Twin preparation failed." } }));
    process.exitCode = 1;
  });
