// A product UI shot: the real captured screen in a frameless card, a camera that glides between the parts that
// matter, and a cursor that glides and clicks. Every position is a pure function of time; nothing drifts while it
// holds. Targets ("capture.target") are the boxes scripts/capture.mjs measured in the real app.
import { p, glide, ease, clamp, lerp, move } from "../core/motion.js";

const POINTER = `<svg class="cursor" viewBox="0 0 34 46"><path d="M2 2v36l9.5-9 6.5 15 6-2.6-6.4-14.6H31z" fill="#1d1c1a" stroke="#fff" stroke-width="2.5" stroke-linejoin="round"/></svg>`;

export function uiGeometry(manifest, width, height) {
  const { width: vw, height: vh } = manifest.viewport;
  // Leave the bottom band for headlines and equal margins elsewhere.
  const fit = Math.min((width - 2 * 56) / vw, (height - 2 * 56 - 200) / vh);
  // Whole pixels, so the card is never resampled on its way to the screen.
  const w = Math.round(vw * fit), h = Math.round(vh * fit);
  return { vw, vh, fit: w / vw, w, h, left: Math.round((width - w) / 2), top: 56 };
}

function rect(manifest, ref) {
  const [capture, target] = ref.split(".");
  const box = manifest.captures[capture]?.targets?.[target];
  if (!box) throw new Error(`No captured target "${ref}". Add it to edit/capture.js and run the capture again.`);
  return box;
}

// Camera state: zoom and the image point at the centre of the card.
function cameraState(manifest, g, key) {
  if (!key.target) return { z: 1, cx: g.vw / 2, cy: g.vh / 2 };
  const box = rect(manifest, key.target);
  const z = clamp(key.zoom ?? Math.min(0.7 * g.vw / box.width, 0.7 * g.vh / box.height), 1, 1.8);
  const half = [g.vw / (2 * z), g.vh / (2 * z)];
  return { z, cx: clamp(box.x + box.width / 2, half[0], g.vw - half[0]), cy: clamp(box.y + box.height / 2, half[1], g.vh - half[1]) };
}
const mix = (a, b, k) => ({ z: Math.exp(lerp(Math.log(a.z), Math.log(b.z), k)), cx: lerp(a.cx, b.cx, k), cy: lerp(a.cy, b.cy, k) });

/** Where the camera is at `t`. A move that starts before the previous one finished starts from where it got to. */
export function cameraAt(manifest, g, keys, t) {
  let from = { z: 1, cx: g.vw / 2, cy: g.vh / 2 }, seg = null;
  for (const key of keys ?? []) {
    if (key.at > t) break;
    if (seg) from = mix(seg.from, seg.to, p(key.at, seg.key.at, seg.key.dur ?? 1.3, ease));
    seg = { from, to: cameraState(manifest, g, key), key };
  }
  return seg ? mix(seg.from, seg.to, p(t, seg.key.at, seg.key.dur ?? 1.3, ease)) : from;
}

/** Where the pointer is (image coordinates), and how far into a click it is. */
export function cursorAt(manifest, g, keys, t) {
  const moves = (keys ?? []).filter((key) => key.target);
  if (!moves.length || t < moves[0].at) return null;
  const point = (key) => { const box = rect(manifest, key.target); return [box.x + box.width / 2, box.y + box.height / 2]; };
  const first = point(moves[0]);
  let at = [first[0] + 140, first[1] + 160];
  for (const key of moves) {
    if (key.at > t) break;
    const to = point(key), k = p(t, key.at, key.dur ?? 0.9, glide);
    at = [lerp(at[0], to[0], k), lerp(at[1], to[1], k)];
  }
  const click = (keys ?? []).filter((key) => key.click && key.at <= t).at(-1);
  return { x: at[0], y: at[1], appear: p(t, moves[0].at, 0.3), click: click ? t - click.at : null };
}

// Decoded screenshots, kept per page. The pixels drawn depend only on the image and the camera, never on history.
const images = new Map();
async function load(src) {
  let img = images.get(src);
  if (!img) { img = new Image(); img.src = src; images.set(src, img); }
  await img.decode();
  return img;
}

export async function renderUi(host, cursorHost, manifest, shot, t, width, height) {
  host.replaceChildren();
  cursorHost.replaceChildren();
  const g = uiGeometry(manifest, width, height);
  const state = (shot.images ?? []).filter((item) => item.at <= t).at(-1) ?? shot.images?.[0];
  if (!state) throw new Error(`UI shot "${shot.id}" has no images`);
  const capture = manifest.captures[state.capture];
  if (!capture) throw new Error(`No capture named "${state.capture}". Run node scripts/capture.mjs.`);
  const cam = cameraAt(manifest, g, shot.camera, t);
  const img = await load(`/output/ui/${capture.image}`);
  // The camera crops the screenshot and draws it at exact device pixels on a canvas. A CSS scale transform (or a
  // resized <img>) let Chrome resample it slightly differently depending on the page's history, so a held zoom was
  // not pixel-identical across renderer pages.
  const frame = document.createElement("div");
  frame.className = "ui-frame";
  Object.assign(frame.style, { left: `${g.left}px`, top: `${g.top}px`, width: `${g.w}px`, height: `${g.h}px` });
  const canvas = document.createElement("canvas"), dpr = window.devicePixelRatio;
  canvas.width = Math.round(g.w * dpr);
  canvas.height = Math.round(g.h * dpr);
  Object.assign(canvas.style, { width: `${g.w}px`, height: `${g.h}px`, display: "block" });
  const k = img.naturalWidth / g.vw, sw = g.vw / cam.z, sh = g.vh / cam.z;
  const ctx = canvas.getContext("2d");
  ctx.imageSmoothingEnabled = true;
  ctx.imageSmoothingQuality = "high";
  ctx.drawImage(img, (cam.cx - sw / 2) * k, (cam.cy - sh / 2) * k, sw * k, sh * k, 0, 0, canvas.width, canvas.height);
  frame.appendChild(canvas);
  host.appendChild(frame);
  const pointer = cursorAt(manifest, g, shot.cursor, t);
  if (!pointer) return;
  const x = g.left + g.w / 2 + (pointer.x - cam.cx) * g.fit * cam.z, y = g.top + g.h / 2 + (pointer.y - cam.cy) * g.fit * cam.z;
  if (pointer.click !== null && pointer.click < 0.5) {
    const ripple = document.createElement("div"), k = p(pointer.click, 0, 0.5, ease);
    ripple.className = "ripple";
    ripple.style.left = `${x}px`;
    ripple.style.top = `${y}px`;
    ripple.style.transform = `perspective(100px) translate3d(0, 0, 0) scale(${(0.4 + 0.8 * k).toFixed(4)})`;
    ripple.style.opacity = (1 - k).toFixed(4);
    cursorHost.appendChild(ripple);
  }
  cursorHost.insertAdjacentHTML("beforeend", POINTER);
  const el = cursorHost.lastElementChild;
  const press = pointer.click !== null && pointer.click < 0.3 ? 1 - 0.12 * Math.sin(Math.PI * pointer.click / 0.3) : 1;
  el.style.transformOrigin = "2px 2px";
  el.style.transform = move(x - 2, y - 2, press);
  el.style.opacity = pointer.appear >= 0.999 ? "" : pointer.appear.toFixed(4);
}
