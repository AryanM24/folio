import { createHash, randomUUID } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync, renameSync, appendFileSync, openSync, closeSync, unlinkSync, statSync } from "node:fs";
import { resolve, join } from "node:path";

export class UgcError extends Error {
  constructor(code, message) { super(message); this.name = "UgcError"; this.code = code; }
}
export function ensure(condition, code, message) { if (!condition) throw new UgcError(code, message); }
export function micros(value, name = "amount") {
  ensure(typeof value === "string" && /^\d+$/.test(value), "INVALID_MONEY", `${name} must be an integer string in USD micros.`);
  return BigInt(value);
}
export function safeId(value) {
  ensure(typeof value === "string" && /^[a-zA-Z0-9][a-zA-Z0-9_-]{0,79}$/.test(value), "INVALID_ID", "Use an ID containing letters, numbers, underscores or hyphens (up to 80 characters).");
  return value;
}
export const digest = (bytes) => createHash("sha256").update(bytes).digest("hex");
export function canonical(value) {
  if (Array.isArray(value)) return value.map(canonical);
  if (value && typeof value === "object") return Object.fromEntries(Object.keys(value).sort().map((key) => [key, canonical(value[key])]));
  return value;
}
export const requestHash = (value) => digest(JSON.stringify(canonical(value)));
export const projectRoot = (value) => resolve(value ?? ".");
export const stateFile = (root) => join(root, "ugc", "project.json");
export function readJson(file) {
  try { return JSON.parse(readFileSync(file, "utf8")); }
  catch (error) { throw new UgcError("INVALID_JSON", `Cannot read JSON file ${file}: ${error.message}`); }
}
export function atomicJson(file, value) {
  mkdirSync(resolve(file, ".."), { recursive: true });
  const temp = `${file}.${randomUUID()}.tmp`;
  writeFileSync(temp, `${JSON.stringify(value, null, 2)}\n`, { mode: 0o600 });
  renameSync(temp, file);
}
export function readProject(root) {
  const value = readJson(stateFile(root));
  ensure(value.schemaVersion === 1 && value.id && value.assets && value.stages, "PROJECT_VERSION", "Unsupported UGC project. Initialize a new project or restore its manifest.");
  micros(value.budgetMicros, "Project budget");
  return value;
}
export function saveProject(root, project, event, details = {}) {
  project.updatedAt = new Date().toISOString();
  atomicJson(stateFile(root), project);
  appendFileSync(join(root, "ugc", "journal.jsonl"), `${JSON.stringify({ at: project.updatedAt, event, revision: project.revision, ...details })}\n`, { mode: 0o600 });
}
export function initialize(root, options = {}) {
  ensure(!existsSync(stateFile(root)), "PROJECT_EXISTS", "This project already has a UGC manifest; use status or plan.");
  const mode = options.mode ?? "talking-head";
  ensure(["talking-head", "template-remake", "react"].includes(mode), "INVALID_MODE", "Mode must be talking-head, template-remake or react.");
  const budgetMicros = options["budget-micros"] ?? "0";
  micros(budgetMicros, "Project budget");
  mkdirSync(join(root, "ugc", "receipts"), { recursive: true });
  const runId = options["run-id"] ?? randomUUID();
  // The same shape as the invoke contract's z.uuid(): RFC 9562 version and variant, or the nil and max UUIDs.
  ensure(/^([0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}|00000000-0000-0000-0000-000000000000|ffffffff-ffff-ffff-ffff-ffffffffffff)$/i.test(runId), "RUN_ID", "Use an existing O11 task UUID or omit --run-id.");
  const project = { schemaVersion: 1, id: randomUUID(), runId, revision: 1, mode, budgetMicros,
    wallet: { cli: options.cli ?? process.env.O11_CLI ?? "o11", profile: options.profile ?? process.env.O11_PROFILE ?? null,
      card: options.card ?? null, origin: options.origin ?? null }, assets: {}, stages: {}, history: [], createdAt: new Date().toISOString() };
  saveProject(root, project, "initialized", { mode, budgetMicros });
  return project;
}
export async function withProject(root, action) {
  const lock = join(root, "ugc", "project.lock");
  ensure(existsSync(stateFile(root)), "PROJECT_MISSING", "Initialize the UGC project first.");
  if (existsSync(lock)) {
    let owner;
    try { owner = JSON.parse(readFileSync(lock, "utf8")); } catch { owner = {}; }
    let alive = false;
    if (Number.isInteger(owner.pid)) { try { process.kill(owner.pid, 0); alive = true; } catch {} }
    ensure(!alive && Date.now() - statSync(lock).mtimeMs > 1000, "PROJECT_BUSY", "Another UGC command holds this project lock. Retry after it finishes; abandoned process locks are recoverable.");
    unlinkSync(lock);
  }
  let fd;
  try { fd = openSync(lock, "wx", 0o600); }
  catch { throw new UgcError("PROJECT_BUSY", "Another command acquired this project. Retry after it finishes."); }
  writeFileSync(fd, JSON.stringify({ pid: process.pid, at: new Date().toISOString() }));
  try { return await action(readProject(root)); }
  finally { closeSync(fd); unlinkSync(lock); }
}
export const pendingStates = new Set(["submitting", "pending", "unknown", "awaiting_approval"]);
export function budget(project) {
  let spent = 0n, held = 0n;
  const invocations = new Map();
  for (const stage of [...Object.values(project.stages), ...project.history]) {
    const key = stage.invocationId ?? stage;
    const prior = invocations.get(key) ?? { spent: 0n, held: 0n };
    const billed = micros(stage.billedMicros ?? "0");
    const reserved = pendingStates.has(stage.state) ? micros(stage.reservedMicros ?? stage.maxCostMicros ?? "0") : 0n;
    invocations.set(key, { spent: billed > prior.spent ? billed : prior.spent, held: reserved > prior.held ? reserved : prior.held });
  }
  for (const cost of invocations.values()) { spent += cost.spent; held += cost.held; }
  const limit = micros(project.budgetMicros);
  return { budgetMicros: String(limit), spentMicros: String(spent), heldMicros: String(held), remainingMicros: String(limit - spent - held) };
}
export function invalidate(root, project, changedId) {
  const affected = new Set([changedId]);
  let changed = true;
  while (changed) {
    changed = false;
    for (const [id, stage] of Object.entries(project.stages)) {
      if (!affected.has(id) && (stage.dependsOn ?? []).some((dependency) => affected.has(dependency))) {
        affected.add(id); changed = true;
      }
    }
  }
  const descendants = [...affected].filter((id) => id !== changedId && project.stages[id]);
  for (const id of descendants) ensure(!pendingStates.has(project.stages[id].state), "DEPENDENCY_BUSY", `Stage ${id} is still running. Finish or cancel it before changing its input dependency.`);
  for (const id of descendants) project.stages[id].stale = true;
  project.revision += 1;
  saveProject(root, project, "invalidated", { changedId, affected: [...affected] });
}
