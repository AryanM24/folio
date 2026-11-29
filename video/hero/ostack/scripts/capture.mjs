// Captures the real product's screens for UI shots: each state in edit/capture.js at 2× pixels, plus the boxes of its
// targets for the camera and cursor. Every run starts from nothing, so an old capture is never reused.
// Usage: node scripts/capture.mjs                 capture every state
//        node scripts/capture.mjs --login <url>   open Chrome so the user signs in; saves media/auth.json
import { chromium } from "playwright-core";
import { chmodSync, existsSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { VIEWPORT, CAPTURES } from "../edit/capture.js";
import { arg, fail, launchOptions, MEDIA, OUT } from "./lib/config.mjs";

const auth = join(MEDIA, "auth.json");
const login = arg("login");
if (login) {
  // The user signs in themselves; their password never passes through the agent.
  mkdirSync(MEDIA, { recursive: true });
  const browser = await chromium.launch(launchOptions({ headless: false }));
  const context = await browser.newContext({ viewport: VIEWPORT });
  await (await context.newPage()).goto(login);
  console.log("Sign in in the Chrome window, then press Enter here.");
  await new Promise((r) => process.stdin.once("data", r));
  // The saved session is a login credential: owner-only folder and file, tightened even if it already existed.
  const state = await context.storageState();
  mkdirSync(MEDIA, { recursive: true, mode: 0o700 });
  writeFileSync(auth, JSON.stringify(state), { mode: 0o600 });
  chmodSync(auth, 0o600);
  await browser.close();
  console.log(`Saved the session to ${auth} (never commit it).`);
  process.exit(0);
}
if (!CAPTURES.length) fail("edit/capture.js lists no captures.");
const dir = join(OUT, "ui");
rmSync(dir, { recursive: true, force: true });
mkdirSync(dir, { recursive: true });
const browser = await chromium.launch(launchOptions());
const context = await browser.newContext({ viewport: VIEWPORT, deviceScaleFactor: 2, reducedMotion: "reduce", ...(existsSync(auth) ? { storageState: auth } : {}) });
const captures = {};
for (const capture of CAPTURES) {
  const page = await context.newPage();
  await page.goto(capture.url, { waitUntil: "networkidle" });
  for (const action of capture.actions ?? []) {
    if (action.click) await page.locator(action.click).first().click();
    else if (action.hover) await page.locator(action.hover).first().hover();
    else if (action.fill) await page.locator(action.fill[0]).first().fill(action.fill[1]);
    else if (action.press) await page.keyboard.press(action.press);
    else if (action.waitFor) await page.locator(action.waitFor).first().waitFor();
    else if (action.wait) await page.waitForTimeout(action.wait);
    else if (action.scroll) await page.mouse.wheel(action.scroll[0], action.scroll[1]);
    else if (action.goto) await page.goto(action.goto, { waitUntil: "networkidle" });
    else fail(`${capture.name}: unknown action ${JSON.stringify(action)}`);
  }
  if (capture.waitFor) await page.locator(capture.waitFor).first().waitFor();
  await page.addStyleTag({ content: "*, *::before, *::after { caret-color: transparent !important; transition: none !important; animation: none !important; }" });
  await page.evaluate(() => document.fonts.ready);
  await page.mouse.move(-10, -10);
  await page.waitForTimeout(300);
  const image = `${capture.name}.png`;
  await page.screenshot({ path: join(dir, image), animations: "disabled" });
  const targets = {};
  for (const [key, selector] of Object.entries(capture.targets ?? {})) {
    const box = await page.locator(selector).first().boundingBox();
    if (!box) fail(`${capture.name}: target "${key}" (${selector}) is not on screen.`);
    targets[key] = box;
  }
  captures[capture.name] = { image, url: page.url(), targets };
  await page.close();
  console.log(`${capture.name}: ${Object.keys(targets).length} targets`);
}
await browser.close();
writeFileSync(join(dir, "manifest.json"), JSON.stringify({ stamp: JSON.stringify({ VIEWPORT, CAPTURES }), viewport: VIEWPORT, captures }, null, 2));
console.log(`${CAPTURES.length} states captured in ${dir}. Look at every image before using it: no real customer data.`);
