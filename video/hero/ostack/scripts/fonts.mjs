// Downloads open-licence fonts into media/fonts/ so captions and overlays use a real typeface instead of whatever
// this computer falls back to. Only fonts under the SIL Open Font License are fetched: the licence is read from the
// Fontsource catalogue before anything is saved, the licence text is saved beside the font, and every file is
// recorded in media/fonts/fonts.json with where it came from. Font files stay in media/, which is never committed.
// Usage: node scripts/fonts.mjs "TikTok Sans" Montserrat --weights 500,700
//        node scripts/fonts.mjs --style        every font edit/style.json names under media/fonts/
//        node scripts/fonts.mjs --list         what is already downloaded
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { arg, fail, flag, MEDIA, ROOT } from "./lib/config.mjs";

const DIR = join(MEDIA, "fonts"), RECORD = join(DIR, "fonts.json");
export const slug = (family) => family.trim().toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
/** Where a family's weight is saved, relative to the video folder: media/fonts/tiktok-sans-600.woff2 */
export const fontPath = (family, weight) => `media/fonts/${slug(family)}-${weight}.woff2`;

async function get(url, as = "json") {
  const response = await fetch(url, { headers: { "user-agent": "launch-video-kit" } });
  if (!response.ok) throw new Error(`${url} answered ${response.status}`);
  return as === "json" ? response.json() : as === "text" ? response.text() : Buffer.from(await response.arrayBuffer());
}

export async function fetchFont(family, weights) {
  const id = slug(family);
  const info = await get(`https://api.fontsource.org/v1/fonts/${id}`).catch(() => fail(`No font called "${family}" in the Fontsource catalogue (looked for "${id}").`));
  if (!/^OFL/i.test(info.license ?? "")) fail(`${info.family} is licensed ${info.license ?? "unknown"}, not the SIL Open Font License. It was not downloaded.`);
  const wanted = weights.length ? weights : [info.weights.includes(400) ? 400 : info.weights[0]];
  const missing = wanted.filter((weight) => !info.weights.includes(weight));
  if (missing.length) fail(`${info.family} has no weight ${missing.join(", ")}. It has ${info.weights.join(", ")}.`);
  mkdirSync(DIR, { recursive: true });
  // The licence text itself, from the Google Fonts repository the catalogue takes this family from.
  const licenceFile = `media/fonts/${id}-OFL.txt`, licenceUrl = `https://raw.githubusercontent.com/google/fonts/main/ofl/${id.replaceAll("-", "")}/OFL.txt`;
  const licence = await get(licenceUrl, "text").catch(() => null);
  if (!licence || !/SIL OPEN FONT LICENSE/i.test(licence)) fail(`Could not read the licence text for ${info.family} at ${licenceUrl}. It was not downloaded.`);
  writeFileSync(join(ROOT, licenceFile), licence);
  const record = existsSync(RECORD) ? JSON.parse(readFileSync(RECORD, "utf8")) : [];
  for (const weight of wanted) {
    const url = `https://cdn.jsdelivr.net/fontsource/fonts/${id}@${info.npmVersion ?? "latest"}/latin-${weight}-normal.woff2`;
    const bytes = await get(url, "bytes"), file = fontPath(info.family, weight);
    if (bytes.subarray(0, 4).toString("latin1") !== "wOF2") fail(`${url} did not return a WOFF2 font.`);
    writeFileSync(join(ROOT, file), bytes);
    const entry = { family: info.family, weight, file, subset: "latin", licence: info.license, licenceFile, licenceUrl, source: url, version: info.npmVersion ?? null,
      sha256: createHash("sha256").update(bytes).digest("hex"), fetchedAt: new Date().toISOString() };
    record.splice(0, record.length, ...record.filter((item) => item.file !== file), entry);
    console.log(`${info.family} ${weight}: ${file} (${info.license}, ${Math.round(bytes.length / 1024)} kB)`);
  }
  writeFileSync(RECORD, `${JSON.stringify(record, null, 2)}\n`);
}

/** Fonts a style names under media/fonts/, as [family, weight] pairs. */
export function styleFonts(style) {
  const fonts = [style?.captions?.font, ...(style?.overlays ?? []).map((overlay) => overlay?.font)];
  return fonts.filter((font) => font?.family && typeof font.file === "string" && font.file.startsWith("media/fonts/")).map((font) => [font.family, Number(font.weight ?? 400), font.file]);
}

if (import.meta.url === `file://${process.argv[1]}`) {
  if (flag("list")) {
    const record = existsSync(RECORD) ? JSON.parse(readFileSync(RECORD, "utf8")) : [];
    for (const item of record) console.log(`${item.family} ${item.weight}: ${item.file} (${item.licence})`);
    console.log(`${record.length} font file(s) in media/fonts/`);
  } else if (flag("style")) {
    const file = join(ROOT, "edit", "style.json");
    if (!existsSync(file)) fail("No edit/style.json to read fonts from.");
    const wanted = styleFonts(JSON.parse(readFileSync(file, "utf8")));
    if (!wanted.length) console.log("edit/style.json names no font under media/fonts/.");
    for (const [family, weight, path] of wanted) {
      if (path !== fontPath(family, weight)) fail(`edit/style.json names ${path} for ${family} ${weight}; this script saves that font as ${fontPath(family, weight)}. Use that path.`);
      if (existsSync(join(ROOT, path))) console.log(`${family} ${weight}: already at ${path}`);
      else await fetchFont(family, [weight]);
    }
  } else {
    const weights = String(arg("weights", "")).split(",").map(Number).filter(Boolean);
    const families = process.argv.slice(2).filter((value, i, all) => !value.startsWith("--") && all[i - 1] !== "--weights");
    if (!families.length) fail('Usage: node scripts/fonts.mjs "TikTok Sans" Montserrat --weights 500,700   (or --style, or --list)');
    for (const family of families) await fetchFont(family, weights);
  }
}
