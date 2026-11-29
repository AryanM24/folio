// The Folio hero's scenes. Every picture of Folio is the app's own drawing (media/ui/*.png, rendered by AppKit from the
// real SwiftUI views at 2x); this file only places those windows on a Mac desktop and moves the camera, the cursor and
// a few labels. Every value is a pure function of the shot's local time, rebuilt from scratch on each frame.
import { p, glide, ease, outCubic, outQuint, clamp, lerp, move } from "../core/motion.js";

const W = 1600, H = 1000, MENU = 28;
const UI = "/media/ui/";

// ---------- small DOM helpers ----------
const el = (tag, cls, style = {}, html = "") => {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  Object.assign(e.style, style);
  if (html) e.innerHTML = html;
  return e;
};
const px = (v) => `${v.toFixed(2)}px`;
const op = (v) => (v >= 0.999 ? "" : clamp(v).toFixed(4));
const pulse = (t, a, d) => (t < a || t > a + d ? 0 : Math.sin(Math.PI * (t - a) / d));

// ---------- camera ----------
// keys: [{ at, x, y, z, dur }] in desktop points; the point (x, y) is held at the canvas centre at zoom z.
function cam(keys, t) {
  let from = { x: W / 2, y: H / 2, z: 1 }, seg = null;
  const mix = (a, b, k) => ({ x: lerp(a.x, b.x, k), y: lerp(a.y, b.y, k), z: Math.exp(lerp(Math.log(a.z), Math.log(b.z), k)) });
  for (const key of keys) {
    if (key.at > t) break;
    if (seg) from = mix(seg.from, seg.to, p(key.at, seg.key.at, seg.key.dur ?? 0.9, seg.key.curve ?? ease));
    seg = { from, to: { x: key.x ?? W / 2, y: key.y ?? H / 2, z: key.z ?? 1 }, key };
  }
  return seg ? mix(seg.from, seg.to, p(t, seg.key.at, seg.key.dur ?? 0.9, seg.key.curve ?? ease)) : from;
}
function applyCam(desk, c) {
  // Keep the desktop covering the frame: never show past its edges.
  const tx = clamp(W / 2 - c.x * c.z, W - W * c.z, 0), ty = clamp(H / 2 - c.y * c.z, H - H * c.z, 0);
  desk.style.transformOrigin = "0 0";
  desk.style.transform = move(tx, ty, c.z);
}

// ---------- desktop pieces ----------
function wallpaper(host) {
  host.appendChild(el("div", "wall"));
}
function menubar(host, { app = "Folio", icon = "icon-idle", active = false } = {}) {
  const bar = el("div", "menubar");
  bar.innerHTML = `<span class="apple">&#xF8FF;</span><b>${app}</b><span>File</span><span>Edit</span><span>View</span><span>Window</span><span>Help</span>
    <span class="right"><span class="mb-folio${active ? " on" : ""}"><img src="${UI}${icon}.png" alt=""></span>
    <svg viewBox="0 0 20 14" class="mb-ico"><path d="M10 13.2 6.6 9.8a4.8 4.8 0 0 1 6.8 0zM4.4 7.6a8 8 0 0 1 11.2 0l-1.3 1.3a6.2 6.2 0 0 0-8.6 0zM2.2 5.4a11.1 11.1 0 0 1 15.6 0l-1.3 1.3a9.3 9.3 0 0 0-13 0z" fill="#fff"/></svg>
    <svg viewBox="0 0 26 13" class="mb-ico bat"><rect x=".7" y=".7" width="21.6" height="11.6" rx="3.4" fill="none" stroke="#fff" stroke-opacity=".55" stroke-width="1.2"/><rect x="2.4" y="2.4" width="15" height="8.2" rx="2" fill="#fff"/><path d="M23.6 4.6v3.8a2 2 0 0 0 0-3.8z" fill="#fff" fill-opacity=".55"/></svg>
    <svg viewBox="0 0 18 14" class="mb-ico"><rect x="1" y="1" width="16" height="5" rx="2.5" fill="none" stroke="#fff" stroke-width="1.3"/><circle cx="13.5" cy="3.5" r="1.6" fill="#fff"/><rect x="1" y="8" width="16" height="5" rx="2.5" fill="none" stroke="#fff" stroke-width="1.3"/><circle cx="4.5" cy="10.5" r="1.6" fill="#fff"/></svg>
    <span>Tue Dec 2&nbsp;&nbsp;9:41 AM</span></span>`;
  host.appendChild(bar);
}
// Where the Folio glyph sits in the menu bar (desktop points), for the cursor and the popover.
const MB_FOLIO = { x: 1301, y: MENU / 2 };

// A real window: the app's drawing, rounded and shadowed like macOS, with the traffic lights of a focused window
// painted over the inactive grey ones at the exact positions AppKit drew them (14pt circles, centres 15.75pt down).
function windowEl(src, x, y, w, h, { focused = true, scale = 1, opacity = 1, origin = "50% 50%", dy = 0 } = {}) {
  const box = el("div", "win", { left: px(x), top: px(y), width: px(w), height: px(h), transformOrigin: origin });
  box.style.transform = move(0, dy, scale);
  box.style.opacity = op(opacity);
  box.appendChild(el("img", "", { width: px(w), height: px(h) })).src = UI + src;
  if (focused) {
    const k = w / ({ 1180: 1180, 1440: 1440 }[Math.round(w)] ?? w);
    box.insertAdjacentHTML("beforeend", `<svg class="lights" viewBox="0 0 70 32" style="width:${70 * k}px;height:${32 * k}px">
      <circle cx="15.75" cy="15.75" r="6.5" fill="#ff5f57" stroke="#e0443e" stroke-width=".6"/>
      <circle cx="38.75" cy="15.75" r="6.5" fill="#febc2e" stroke="#dea123" stroke-width=".6"/>
      <circle cx="61.75" cy="15.75" r="6.5" fill="#28c840" stroke="#1aab29" stroke-width=".6"/></svg>`);
  }
  return box;
}
// A floating panel (popover, convert panel, result card): the app's drawing in rounded chrome.
function panel(src, x, y, w, h, { radius = 14, scale = 1, opacity = 1, origin = "50% 0%", cls = "" } = {}) {
  const box = el("div", `panel ${cls}`, { left: px(x), top: px(y), width: px(w), height: px(h), borderRadius: px(radius), transformOrigin: origin });
  box.style.transform = move(0, 0, scale);
  box.style.opacity = op(opacity);
  box.appendChild(el("img", "", { width: px(w), height: px(h) })).src = UI + src;
  return box;
}

// The macOS arrow, drawn at 1x desktop points so it zooms with the camera like a screen recording.
const ARROW = `<svg viewBox="0 0 24 34" class="arrow"><path d="M2 1.5v26.2l6.4-6.1 4.3 10 4.4-1.9-4.2-9.8H22z" fill="#000" stroke="#fff" stroke-width="1.6" stroke-linejoin="round"/></svg>`;
function cursor(host, keys, clicks, t) {
  if (!keys.length || t < keys[0].at - 0.001) return;
  let at = [keys[0].x, keys[0].y];
  for (const key of keys) {
    if (key.at > t) break;
    const k = p(t, key.at, key.dur ?? 0.6, glide);
    at = [lerp(at[0], key.x, k), lerp(at[1], key.y, k)];
  }
  const click = clicks.filter((c) => c <= t).at(-1);
  const since = click === undefined ? 9 : t - click;
  if (since < 0.45) {
    const k = p(since, 0, 0.45, outCubic);
    const ring = el("div", "ripple-ring", { left: px(at[0]), top: px(at[1]), opacity: op(1 - k) });
    ring.style.transform = `translate(-50%, -50%) ${move(0, 0, 0.3 + 0.9 * k)}`;
    host.appendChild(ring);
  }
  const c = el("div", "cur", { left: px(at[0] - 2), top: px(at[1] - 1) }, ARROW);
  const press = since < 0.18 ? 1 - 0.14 * Math.sin(Math.PI * since / 0.18) : 1;
  c.style.transformOrigin = "2px 1px";
  c.style.transform = move(0, 0, press);
  host.appendChild(c);
}

// A label in the frame (not on the desktop, so it never zooms): a dark capsule with the fold-blue square.
function label(host, text, t, a, b, side = "left") {
  if (t < a || t > b + 0.5) return;
  const inK = p(t, a, 0.55, outQuint), outK = p(t, b, 0.4, ease);
  const box = el("div", `label ${side}`, {}, `<i></i><span>${text}</span>`);
  box.style.opacity = op(Math.min(p(t, a, 0.2, outCubic), 1 - outK));
  box.style.transform = move(0, (1 - inK) * 40 - outK * 20);
  host.appendChild(box);
}
// A keycap that presses down (⌘K, Return).
function keys(host, caps, t, a, b) {
  if (t < a || t > b + 0.3) return;
  const row = el("div", "keys");
  caps.forEach((cap, i) => {
    const d = a + 0.08 + i * 0.12;
    const k = el("div", `key${cap.length > 1 ? " wide" : ""}`, {}, cap);
    const down = pulse(t, d, 0.22);
    k.style.transform = move(0, down * 6 + (1 - p(t, a, 0.35, outQuint)) * 50);
    k.style.boxShadow = `0 ${(8 - down * 6).toFixed(1)}px 0 #b9b9bf, 0 ${(18 - down * 10).toFixed(1)}px 34px rgba(0,0,0,.35)`;
    row.appendChild(k);
  });
  row.style.opacity = op(Math.min(p(t, a, 0.15, outCubic), 1 - p(t, b, 0.3, ease)));
  host.appendChild(row);
}
// Motion blur for whip moves: strongest mid-move.
const whip = (t, a, d) => (t < a || t > a + d ? 0 : Math.sin(Math.PI * (t - a) / d));

// ---------- scenes ----------
const WS = { x: 210, y: 140, w: 1180, h: 760 }; // the Folio workspace window on the desktop

function intro(stage, t) {
  const desk = el("div", "desk");
  wallpaper(desk);
  menubar(desk);
  const rise = p(t, 0.15, 1.1, glide);
  desk.appendChild(windowEl("ws-home.png", WS.x, WS.y, WS.w, WS.h, { scale: 0.82 + 0.18 * rise, opacity: p(t, 0.15, 0.35, outCubic), dy: (1 - rise) * 120 }));
  stage.appendChild(desk);
  applyCam(desk, cam([{ at: 0, z: 1.14, y: 560 }, { at: 0.15, z: 1, dur: 1.3, curve: glide }, { at: 1.8, x: 1000, y: 330, z: 1.12, dur: 0.9 }], t));
  const cur = el("div", "layer");
  cursor(cur, [{ at: 1.2, x: 980, y: 640 }, { at: 1.5, x: MB_FOLIO.x + 2, y: MB_FOLIO.y + 2, dur: 0.95 }], [], t);
  desk.appendChild(cur);
}

function shelf(stage, t, frame) {
  const desk = el("div", "desk");
  wallpaper(desk);
  const running = t >= 3.4 && t < 4.75;
  const icon = !running ? "icon-idle" : t < 4.0 ? "icon-p40" : "icon-p80";
  menubar(desk, { active: t >= 0.15 && t < 2.15, icon });
  desk.appendChild(windowEl("ws-home.png", WS.x, WS.y, WS.w, WS.h, { focused: false }));
  // The popover drops from the menu bar icon.
  if (t >= 0.15 && t < 2.35) {
    const k = p(t, 0.15, 0.45, outQuint), out = p(t, 2.05, 0.25, ease);
    const src = t < 2.0 ? "shelf-clipboard.png" : "shelf-clipboard.png";
    const pop = panel(src, MB_FOLIO.x - 148, MENU + 8, 296, 403, { scale: (0.92 + 0.08 * k) * (1 - 0.04 * out), opacity: Math.min(k * 1.4, 1 - out), origin: "148px -8px", cls: "popover" });
    desk.appendChild(pop);
  }
  // The real file, dragged from the desktop onto the shelf's drop zone.
  if (t >= 0.7 && t < 2.05) {
    const k = p(t, 0.75, 1.0, glide);
    const x = lerp(560, MB_FOLIO.x - 48, k), y = lerp(560, 140, k);
    const drop = p(t, 1.8, 0.25, outCubic);
    const card = el("div", "drag", { left: px(x - 60), top: px(y - 45) }, `<img src="${UI}drag-sunset.jpg"><span>Sunset over Alfama.jpg</span>`);
    card.style.transform = move(0, 0, (1 - 0.5 * drop) * (1 + 0.05 * pulse(t, 0.75, 0.3)));
    card.style.opacity = op(1 - drop);
    desk.appendChild(card);
  }
  // Convert panel, centred, as the app shows it.
  if (t >= 2.05 && t < 3.5) {
    const k = p(t, 2.05, 0.45, outQuint), out = p(t, 3.3, 0.2, ease);
    desk.appendChild(panel("convert-panel.png", 800 - 216, 520 - 285, 432, 570, { radius: 18, scale: (0.9 + 0.1 * k) * (1 - 0.06 * out), opacity: Math.min(k * 1.5, 1 - out), origin: "50% 50%" }));
  }
  // The result card in the bottom-right corner: progress, then the result.
  if (t >= 3.35) {
    const k = p(t, 3.35, 0.45, outQuint);
    const done = t >= 4.6;
    const step = Math.min(3, Math.floor((t - 3.4) / 0.3));
    const src = done ? "card-done.png" : `card-run-${Math.max(0, step)}.png`;
    const hgt = done ? 124 : 80;
    const card = panel(src, W - 344 - 24, H - hgt - 24, 344, hgt, { radius: 16, scale: (0.9 + 0.1 * k) * (1 + 0.04 * pulse(t, 4.6, 0.3)), opacity: k, origin: "100% 100%" });
    card.style.transform += ` ${move(0, (1 - k) * 30)}`;
    desk.appendChild(card);
  }
  const cur = el("div", "layer");
  cursor(cur, [
    { at: 0, x: MB_FOLIO.x + 2, y: MB_FOLIO.y + 2 },
    { at: 0.55, x: 560, y: 560, dur: 0.2 },
    { at: 0.75, x: MB_FOLIO.x - 48, y: 140, dur: 1.0 },
    { at: 2.5, x: 800 - 216 + 366, y: 520 - 285 + 528, dur: 0.7 },
  ], [0.1, 1.85, 3.25], t);
  desk.appendChild(cur);
  stage.appendChild(desk);
  applyCam(desk, cam([
    { at: 0, x: 1000, y: 330, z: 1.12 },
    { at: 0.05, x: 1180, y: 250, z: 1.55, dur: 0.6 },
    { at: 0.55, x: 980, y: 300, z: 1.25, dur: 0.7 },
    { at: 2.0, x: 800, y: 520, z: 1.25, dur: 0.6 },
    { at: 3.3, x: 1250, y: 860, z: 1.6, dur: 0.6 },
    { at: 4.7, x: 1380, y: 890, z: 2.05, dur: 0.5, curve: glide },
    { at: 5.6, x: 1250, y: 820, z: 1.5, dur: 0.8 },
  ], t));
  label(frame, "Drop a file on the menu bar", t, 0.6, 2.0);
  label(frame, "Converted. 52% smaller.", t, 4.75, 6.1);
}

function palette(stage, t, frame) {
  const desk = el("div", "desk");
  wallpaper(desk);
  menubar(desk);
  const n = t < 0.75 ? -1 : Math.min(7, Math.floor((t - 1.05) / 0.12) + 1);
  const src = n < 0 ? "ws-home.png" : `ws-palette-${Math.max(0, n)}.png`;
  desk.appendChild(windowEl(src, WS.x, WS.y, WS.w, WS.h, { scale: 1 + 0.012 * pulse(t, 0.75, 0.25) }));
  stage.appendChild(desk);
  // ⌘K at 0.55, the palette opens at 0.75; typing from 1.05; Return at 2.55.
  applyCam(desk, cam([
    { at: 0, x: 800, y: 520, z: 1.35 },
    { at: 0.02, x: 800, y: 520, z: 1.0, dur: 0.5, curve: glide },
    { at: 0.8, x: WS.x + 590, y: WS.y + 250, z: 1.55, dur: 0.6, curve: glide },
    { at: 2.5, x: WS.x + 470, y: WS.y + 222, z: 1.95, dur: 0.5 },
  ], t));
  keys(frame, ["⌘", "K"], t, 0.3, 0.9);
  keys(frame, ["return"], t, 2.4, 2.95);
  if (t > 3.15) stage.style.filter = `blur(${(whip(t, 3.15, 0.5) * 14).toFixed(2)}px)`;
  label(frame, "⌘K finds everything", t, 1.1, 2.6);
}

const CARD = { // card boxes in ws-library / ws-select-* (window points)
  studio: [447, 137, 163, 185], lisbon: [265, 344, 165, 185], invoice: [810, 344, 164, 185], combined: [265, 137, 160, 185],
};
function combine(stage, t, frame) {
  const desk = el("div", "desk");
  wallpaper(desk);
  menubar(desk);
  const sel = t < 0.55 ? 0 : t < 1.0 ? 1 : t < 1.45 ? 2 : 3;
  const merged = t >= 2.55;
  const src = merged ? "ws-combined-1.png" : sel ? `ws-select-${sel}.png` : "ws-library.png";
  desk.appendChild(windowEl(src, WS.x, WS.y, WS.w, WS.h));
  // The three picked pages lift out and fold into one (pixels cut from the same real frame).
  if (t >= 1.85 && t < 2.75) {
    const k = p(t, 1.9, 0.6, ease);
    for (const [i, name] of ["studio", "lisbon", "invoice"].entries()) {
      const [x, y, w, h] = CARD[name];
      const [tx, ty] = [CARD.combined[0], CARD.combined[1]];
      const ghost = el("div", "ghost", { left: px(WS.x + x), top: px(WS.y + y), width: px(w), height: px(h),
        backgroundImage: `url(${UI}ws-select-3.png)`, backgroundSize: `${WS.w}px ${WS.h}px`, backgroundPosition: `${-x}px ${-y}px` });
      const lift = pulse(t, 1.9, 0.6);
      ghost.style.transform = move(lerp(0, tx - x, k) + i * 6 * (1 - k), lerp(0, ty - y, k) - lift * 40, 1 + 0.12 * lift - 0.08 * k);
      ghost.style.opacity = op(1 - p(t, 2.45, 0.25, ease));
      ghost.style.zIndex = String(3 - i);
      desk.appendChild(ghost);
    }
  }
  if (merged) {
    const [x, y, w, h] = CARD.combined;
    const k = p(t, 2.55, 0.5, outCubic);
    const ring = el("div", "flash", { left: px(WS.x + x - 6), top: px(WS.y + y - 6), width: px(w + 12), height: px(h + 12), opacity: op(1 - k) });
    ring.style.transform = move(0, 0, 1 + 0.12 * k);
    desk.appendChild(ring);
  }
  const cur = el("div", "layer");
  const at = (name) => [WS.x + CARD[name][0] + CARD[name][2] / 2, WS.y + CARD[name][1] + 70];
  cursor(cur, [
    { at: 0, x: 900, y: 700 },
    { at: 0.15, x: at("studio")[0], y: at("studio")[1], dur: 0.4 },
    { at: 0.62, x: at("lisbon")[0], y: at("lisbon")[1], dur: 0.38 },
    { at: 1.07, x: at("invoice")[0], y: at("invoice")[1], dur: 0.38 },
    { at: 1.6, x: 1080, y: 760, dur: 0.6 },
  ], [0.55, 1.0, 1.45], t);
  desk.appendChild(cur);
  stage.appendChild(desk);
  applyCam(desk, cam([
    { at: 0, x: 800, y: 560, z: 1.5 },
    { at: 0.01, x: 830, y: 520, z: 1.22, dur: 0.5, curve: glide },
    { at: 2.4, x: WS.x + 345, y: WS.y + 230, z: 2.0, dur: 0.6, curve: glide },
    { at: 3.6, x: WS.x + 420, y: WS.y + 260, z: 1.6, dur: 0.8 },
  ], t));
  label(frame, "Combine PDFs", t, 1.7, 3.9);
}

// The video editor window: 1440×900 points shown at 0.92 so it fits under the menu bar.
const TL = { s: 0.92, w: 1440 * 0.92, h: 900 * 0.92, x: (W - 1440 * 0.92) / 2, y: 54 };
const tlp = (x, y) => [TL.x + x * TL.s, TL.y + y * TL.s];
function video(stage, t, frame) {
  const desk = el("div", "desk");
  wallpaper(desk);
  menubar(desk);
  const src = t < 2.0 ? "tl-timeline-full.png" : t < 4.5 ? "tl-color-full.png" : "tl-captions-full.png";
  const k = p(t, 0, 0.6, glide);
  desk.appendChild(windowEl(src, TL.x, TL.y, TL.w, TL.h, { dy: (1 - k) * 400, scale: 0.9 + 0.1 * k }));
  // Cuts: the edit points flash as the blade lands (the clips are already split at 0:04 and 0:08).
  for (const [i, x] of [352, 592].entries()) {
    const a = 0.85 + i * 0.4;
    if (t >= a && t < a + 0.5) {
      const [lx, ly] = tlp(x, 684);
      const f = el("div", "blade", { left: px(lx - 2), top: px(ly - 4), height: px(50 * TL.s), opacity: op(1 - p(t, a, 0.5, ease)) });
      f.style.transform = move(0, 0, 1 + 0.6 * p(t, a, 0.5, outCubic));
      desk.appendChild(f);
    }
  }
  // Grade: before and after, wiped across the viewer (both frames from Folio's own renderer).
  if (t >= 3.2 && t < 4.6) {
    const [vx, vy] = tlp(300, 92);
    const vw = 808 * TL.s, vh = 454.5 * TL.s;
    const wipe = p(t, 3.3, 0.9, ease);
    const box = el("div", "wipe", { left: px(vx), top: px(vy), width: px(vw), height: px(vh), opacity: op(p(t, 3.2, 0.12) * (1 - p(t, 4.45, 0.15))) });
    box.innerHTML = `<img src="${UI}view-timeline-5.5.png"><div class="after" style="width:${px(vw * wipe)}"><img src="${UI}view-color-5.5.png" style="width:${px(vw)}"></div>
      <div class="bar" style="left:${px(vw * wipe - 1.5)}"></div>`;
    desk.appendChild(box);
  }
  stage.appendChild(desk);
  applyCam(desk, cam([
    { at: 0, x: 800, y: 520, z: 1 },
    { at: 0.6, ...pt(tlp(470, 720)), z: 1.75, dur: 0.6, curve: glide },
    { at: 2.0, ...pt(tlp(1290, 360)), z: 1.85, dur: 0.55, curve: glide },
    { at: 3.1, ...pt(tlp(704, 320)), z: 1.32, dur: 0.5 },
    { at: 4.5, ...pt(tlp(704, 470)), z: 1.8, dur: 0.5, curve: glide },
    { at: 5.6, ...pt(tlp(720, 560)), z: 1.15, dur: 0.8 },
  ], t));
  label(frame, "Cut", t, 0.8, 1.95);
  label(frame, "Grade", t, 2.15, 4.4);
  label(frame, "Caption", t, 4.6, 6.2);
}
const pt = ([x, y]) => ({ x, y });

const PROMPT = "make Launch brief.md a PDF in my Folio library";
function agent(stage, t, frame, cli) {
  const desk = el("div", "desk");
  wallpaper(desk);
  menubar(desk, { app: "Terminal" });
  const s = 0.74, fw = WS.w * s, fh = WS.h * s, fx = W - fw - 40, fy = 150;
  const src = t < 2.55 ? "ws-agent-0.png" : "ws-agent-2.png";
  desk.appendChild(windowEl(src, fx, fy, fw, fh, { focused: false }));
  // The terminal: an agent session that calls the real folio CLI. Its output line is the CLI's own.
  const k = p(t, 0.05, 0.55, glide);
  const term = el("div", "term", { left: "36px", top: "180px" });
  term.style.transform = move((1 - k) * -500, 0);
  const typed = PROMPT.slice(0, Math.max(0, Math.floor((t - 0.45) / 0.022)));
  const lines = [`<span class="dim">~/Documents/Folio</span>`, `<span class="pr">›</span> ${typed}${t < 1.6 && Math.floor(t * 3) % 2 === 0 ? '<span class="caret"></span>' : ""}`];
  if (t >= 1.75) lines.push("", `<span class="dot">⏺</span> <b>Bash</b>(folio pdf "Launch brief.md")`);
  if (t >= 2.45) lines.push(`  ⎿  <span class="ok">${cli}</span>`);
  if (t >= 3.0) lines.push("", `<span class="dot">⏺</span> Made <b>Launch brief.pdf</b> next to the Markdown file.`);
  term.innerHTML = `<div class="tbar"><i></i><i></i><i></i><span>agent — zsh — 80×24</span></div><pre>${lines.join("\n")}</pre>`;
  desk.appendChild(term);
  if (t >= 2.55) {
    const kk = p(t, 2.55, 0.55, outCubic);
    const ring = el("div", "flash", { left: px(fx + 265 * s - 6), top: px(fy + 137 * s - 6), width: px(160 * s + 12), height: px(185 * s + 12), opacity: op(1 - kk) });
    ring.style.transform = move(0, 0, 1 + 0.15 * kk);
    desk.appendChild(ring);
  }
  stage.appendChild(desk);
  applyCam(desk, cam([
    { at: 0, x: 800, y: 520, z: 1.2 },
    { at: 0.02, x: 800, y: 500, z: 1.0, dur: 0.5, curve: glide },
    { at: 0.5, x: 430, y: 400, z: 1.45, dur: 0.6, curve: glide },
    { at: 2.5, x: fx + 300 * s, y: fy + 230 * s, z: 1.85, dur: 0.55, curve: glide },
    { at: 4.2, x: 800, y: 500, z: 1.0, dur: 0.9 },
  ], t));
  label(frame, "Agents use it too", t, 0.7, 4.6);
}

function end(stage, t) {
  const desk = el("div", "desk");
  wallpaper(desk);
  stage.appendChild(desk);
  applyCam(desk, cam([{ at: 0, z: 1.25 }, { at: 0.01, z: 1.0, dur: 3.0, curve: glide }], t));
  const box = el("div", "endcard");
  const a = p(t, 0.15, 0.8, glide), b = p(t, 0.65, 0.8, glide), c = p(t, 1.1, 0.8, glide);
  box.innerHTML = `<img class="lockup" src="/media/brand/folio-lockup-white.svg"><div class="line1">One fold. Every file.</div><div class="line2">Free and open source, for Mac</div>`;
  const [lk, l1, l2] = box.children;
  lk.style.transform = move(0, (1 - a) * 40, 0.9 + 0.1 * a);
  lk.style.opacity = op(p(t, 0.15, 0.3));
  l1.style.transform = move(0, (1 - b) * 40);
  l1.style.opacity = op(p(t, 0.65, 0.3));
  l2.style.transform = move(0, (1 - c) * 30);
  l2.style.opacity = op(p(t, 1.1, 0.3));
  stage.appendChild(box);
}

const SCENES = { intro, shelf, palette, combine, video, agent, end };
let cli = null;
export async function renderScene(host, frameHost, shot, t) {
  if (cli === null) {
    // The CLI's real output when the frames were captured (media/ui/agent-cli.txt).
    cli = (await (await fetch(`${UI}agent-cli.txt`)).text()).trim().replace(/[&<>]/g, (ch) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" })[ch]);
  }
  host.replaceChildren();
  frameHost.replaceChildren();
  host.style.filter = "";
  SCENES[shot.id](host, t, frameHost, cli);
}
