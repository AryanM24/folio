#!/usr/bin/env node
// Cuts a person out of their background, so a presenter can sit directly over other footage.
//   node scripts/cutout.mjs <clip.mp4> [--out media/broll/<name>-cutout.mov] [--crop w:h:x:y] [--feather 2]
// Writes a .mov whose frames keep transparency. Use it as an inset cutaway with "alpha": true.
// It runs a person-segmentation model in headless Chrome. Nothing is uploaded and nothing is paid for, but the
// model and its runtime (MediaPipe, Apache 2.0) are downloaded on first use, so it needs a network connection.
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { chromium } from "playwright-core";

const FF = process.env.FFMPEG ?? "ffmpeg";
const RUNTIME = "https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@0.10.14";
const MODEL = "https://storage.googleapis.com/mediapipe-models/image_segmenter/selfie_segmenter/float16/latest/selfie_segmenter.tflite";
const fail = (message) => { console.error(message); process.exit(1); };
const flag = (name, fallback = null) => { const i = process.argv.indexOf(`--${name}`); return i > 0 ? process.argv[i + 1] : fallback; };
const ffmpeg = (args, what) => {
  const result = spawnSync(FF, ["-hide_banner", "-v", "error", "-y", ...args], { encoding: "utf8", maxBuffer: 1 << 28 });
  if (result.error) fail(`Could not run ffmpeg (${FF}). Install it or set FFMPEG=<path>.`);
  if (result.status !== 0) fail(`ffmpeg failed ${what}: ${String(result.stderr).trim().split("\n").at(-1)}`);
};

const input = process.argv[2];
if (!input || input.startsWith("--") || !existsSync(input)) fail("Usage: node scripts/cutout.mjs <clip.mp4> [--out <file.mov>] [--crop w:h:x:y] [--feather 2]");
const out = resolve(flag("out", join("media", "broll", `${basename(input).replace(/\.[a-z0-9]+$/i, "")}-cutout.mov`)));
if (!/\.mov$/i.test(out)) fail("--out must end in .mov: that container keeps transparency.");
const crop = flag("crop"), feather = Number(flag("feather", "2"));
if (crop && !/^\d+:\d+:\d+:\d+$/.test(crop)) fail("--crop is w:h:x:y in pixels of the source clip.");

const work = mkdtempSync(join(tmpdir(), "cutout-"));
try {
  ffmpeg(["-i", input, "-an", ...(crop ? ["-vf", `crop=${crop}`] : []), "-q:v", "2", join(work, "in-%06d.jpg")], "reading the clip");
  const frames = readdirSync(work).filter((name) => name.startsWith("in-")).sort();
  if (!frames.length) fail("The clip has no readable picture.");
  const probe = spawnSync(FF, ["-hide_banner", "-i", input], { encoding: "utf8" }).stderr;
  const fps = probe.match(/, ([\d.]+) fps/)?.[1] ?? "30";

  const browser = await chromium.launch({ executablePath: process.env.CHROME || undefined, channel: process.env.CHROME ? undefined : "chrome", args: ["--no-sandbox", "--use-gl=angle", "--use-angle=swiftshader", "--enable-unsafe-swiftshader"] });
  const page = await browser.newPage();
  await page.goto("about:blank");
  const ready = await page.evaluate(async ({ runtime, model }) => {
    try {
      const vision = await import(`${runtime}/vision_bundle.mjs`);
      const files = await vision.FilesetResolver.forVisionTasks(`${runtime}/wasm`);
      window.segmenter = await vision.ImageSegmenter.createFromOptions(files, { baseOptions: { modelAssetPath: model, delegate: "CPU" }, runningMode: "IMAGE", outputConfidenceMasks: true, outputCategoryMask: false });
      window.previous = null;
      return "ok";
    } catch (error) { return String(error?.message ?? error); }
  }, { runtime: RUNTIME, model: MODEL });
  if (ready !== "ok") { await browser.close(); fail(`The segmentation model could not be loaded (${ready}). It is downloaded from the network on first use.`); }

  let done = 0;
  for (const name of frames) {
    const data = readFileSync(join(work, name)).toString("base64");
    const png = await page.evaluate(async ({ data, feather }) => {
      const image = new Image();
      image.src = `data:image/jpeg;base64,${data}`;
      await image.decode();
      const w = image.naturalWidth, h = image.naturalHeight;
      const result = window.segmenter.segment(image);
      const mask = result.confidenceMasks[0], values = mask.getAsFloat32Array(), mw = mask.width, mh = mask.height;
      // Blend with the last frame's mask so the edge does not flicker, then sharpen the soft model edge.
      const blended = new Float32Array(values.length);
      for (let i = 0; i < values.length; i++) blended[i] = window.previous ? 0.65 * values[i] + 0.35 * window.previous[i] : values[i];
      window.previous = Float32Array.from(values);
      const small = new OffscreenCanvas(mw, mh), sctx = small.getContext("2d"), pixels = sctx.createImageData(mw, mh);
      for (let i = 0; i < blended.length; i++) {
        const a = Math.min(1, Math.max(0, (blended[i] - 0.35) / 0.3));
        pixels.data[i * 4 + 3] = Math.round(255 * a * a * (3 - 2 * a));
      }
      sctx.putImageData(pixels, 0, 0);
      const canvas = new OffscreenCanvas(w, h), ctx = canvas.getContext("2d");
      ctx.filter = feather > 0 ? `blur(${feather}px)` : "none";
      ctx.drawImage(small, 0, 0, w, h);
      ctx.filter = "none";
      ctx.globalCompositeOperation = "source-in";
      ctx.drawImage(image, 0, 0);
      result.close?.();
      const blob = await canvas.convertToBlob({ type: "image/png" });
      const bytes = new Uint8Array(await blob.arrayBuffer());
      let text = "";
      for (let i = 0; i < bytes.length; i += 0x8000) text += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
      return btoa(text);
    }, { data, feather });
    writeFileSync(join(work, name.replace("in-", "out-").replace(".jpg", ".png")), Buffer.from(png, "base64"));
    if (++done % 60 === 0) console.log(`${done}/${frames.length} frames`);
  }
  await browser.close();
  mkdirSync(dirname(out), { recursive: true });
  ffmpeg(["-framerate", fps, "-i", join(work, "out-%06d.png"), "-c:v", "png", "-pix_fmt", "rgba", out], "writing the cut-out");
  console.log(`Wrote ${out}: ${frames.length} frames at ${fps} fps with transparency. Use it in edit/cutaways.json with "mode": "inset" and "alpha": true, then run node scripts/prepare.mjs.`);
} finally { rmSync(work, { recursive: true, force: true }); }
