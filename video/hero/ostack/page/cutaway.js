// Draws the cutaway on screen at `t`, if any: a still or a pre-extracted video frame over the speaker, full-frame or
// as an inset card, with an optional slow push. One persistent image, as for footage, so a frame never shows it
// half-decoded. Glass, headlines, overlays and captions sit above it; the speaker's audio is untouched.
import { cutawayAt, cutawayFrames, cutawayPush } from "../core/cutaways.js";

let shown = "";

export async function renderCutaway(host, img, plan, t, { width, height, fps, footage, shapes }) {
  const c = cutawayAt(plan, t);
  host.style.visibility = c ? "visible" : "hidden";
  if (!c) { if (shown) { shown = ""; img.removeAttribute("src"); } return; }
  const frame = Math.min(cutawayFrames(c, fps) - 1, Math.max(0, Math.round((t - c.at) * fps)));
  const src = c.video ? `${footage}/cutaway-${c.index}/f${String(frame).padStart(6, "0")}.${c.alpha ? "png" : "jpg"}` : `/${c.file}`;
  if (src !== shown) { shown = src; img.src = src; await img.decode().catch(() => {}); }
  if (c.mode === "full") Object.assign(host.style, { left: "0px", top: "0px", width: `${width}px`, height: `${height}px`, borderRadius: "0px" });
  else {
    // An inset keeps the picture's own shape, centred on its position.
    const w = c.width * width, h = w / shapes[c.index];
    Object.assign(host.style, { left: `${(c.x * width - w / 2).toFixed(2)}px`, top: `${(c.y * height - h / 2).toFixed(2)}px`, width: `${w.toFixed(2)}px`, height: `${h.toFixed(2)}px`, borderRadius: `${c.radius}px` });
  }
  // A cut-out has no card: nothing behind it, no rounded corners.
  host.dataset.captionsOver = c.captionsOver ? "1" : "";
  host.style.background = c.alpha ? "transparent" : "#000";
  if (c.alpha) host.style.borderRadius = "0px";
  img.style.transform = `scale(${cutawayPush(c, t).toFixed(5)})`;
}
