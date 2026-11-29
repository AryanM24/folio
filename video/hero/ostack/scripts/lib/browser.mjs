// Opens the frame page pinned to the exact canvas and draws frames deterministically. Shared by render and audits.
import { WIDTH, HEIGHT } from "../../edit/timeline.js";

/**
 * scale: 0.5 to review, 1 for the master size, 2 for 4K from a 1920×1080 layout. Without the metrics override the
 * capture follows the headless window, not the canvas, and cuts the bottom off.
 */
export async function openFramePage(browser, server, scale = 1) {
  const page = await browser.newPage({ viewport: { width: WIDTH, height: HEIGHT }, deviceScaleFactor: scale });
  let error = null;
  page.on("pageerror", (e) => { error = e; });
  await page.goto(`${server.url}/page/index.html?scale=${scale}`);
  await page.waitForFunction(() => typeof window.renderFrame === "function", null, { timeout: 30_000 }).catch(() => {});
  if (error) throw error;
  if (!(await page.evaluate(() => typeof window.renderFrame === "function"))) {
    throw new Error("The frame page did not load. Check edit/*.js for a syntax error, and run the capture first for UI shots.");
  }
  const cdp = await page.context().newCDPSession(page);
  await cdp.send("Emulation.setDeviceMetricsOverride", { width: WIDTH, height: HEIGHT, deviceScaleFactor: scale, mobile: false });
  const draw = async (t) => {
    // Build the frame, wait for every image and font, then for two animation frames so the new frame is on screen.
    await page.evaluate(async (x) => {
      await window.renderFrame(x);
      await window.settle();
      await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
    }, t);
    if (error) throw error;
  };
  const capture = async (format = "jpeg") => {
    const { data } = await cdp.send("Page.captureScreenshot", {
      format, ...(format === "jpeg" ? { quality: 95 } : {}), optimizeForSpeed: true, clip: { x: 0, y: 0, width: WIDTH, height: HEIGHT, scale: 1 },
    });
    return Buffer.from(data, "base64");
  };
  // The first captures after load can come from a frame laid out before the override settled (a torn band at the
  // bottom). Draw and discard two frames before any real capture.
  const warm = async (t) => {
    for (const x of [t, t + 0.04]) { await draw(x); await capture(); }
  };
  // Hide some layers (audits look at one layer at a time).
  const only = (hidden) => page.evaluate((names) => {
    for (const [name, el] of Object.entries(window.layers)) el.style.visibility = names.includes(name) ? "hidden" : "";
  }, hidden);
  return { page, draw, capture, warm, only };
}
