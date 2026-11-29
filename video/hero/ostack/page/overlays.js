// Glass components with one motion system: a long overshoot-free glide in, the whole scene settling together like a
// camera easing back, stillness while it holds, and a smooth lift out while the next scene rises in. Every piece is
// rebuilt on every frame, so its pixels depend only on the time, never on which renderer page drew it before.
// Side layout: pieces stack on the shot's open side. Reel layout: pieces are centred at their `y`, above the head.
import { SCENES } from "../edit/scenes.js";
import { LAYOUT, place } from "../edit/timeline.js";
import { p, outCubic, glide, ease, move } from "../core/motion.js";

export const MARGIN = 56;
// Scene times are on the shot's clock (source seconds for a clip); everything here runs in output seconds.
const timed = SCENES.map((e) => ({ ...e, at: place(e.shot, e.a), out: place(e.shot, e.b) }));
// A scene is the pieces of one shot that leave together (same b).
const sceneStart = (e) => Math.min(...timed.filter((o) => o.shot === e.shot && o.b === e.b).map((o) => o.at));

export function renderOverlays(host, shot, t, width) {
  host.replaceChildren();
  const side = shot.overlays;
  const reel = LAYOUT === "reel";
  if (!reel && side !== "left" && side !== "right") return;
  for (const e of timed) {
    if (e.shot !== shot.id || t < e.at || t >= e.out + 0.75) continue;
    const el = document.createElement("div");
    el.className = "piece";
    el.innerHTML = e.body;
    if (e.w) el.style.width = `${e.w}px`;
    host.appendChild(el);
    // Live content first: a capsule that widens changes the width the piece is centred by.
    e.update?.(el, t);
    const k = p(t, e.at, 1.05, glide);
    const fade = p(t, e.at, 0.45, outCubic);
    const g = p(t, sceneStart(e), 1.3, glide);
    const out = e.out > shot.end ? 0 : p(t, e.out, 0.7, ease);
    const [fx, fy] = e.from ?? [0, reel ? 26 : 40];
    const [tx, ty] = e.to ?? [0, -46];
    const w = e.w ?? el.offsetWidth;
    if (reel) {
      el.style.left = `${((width - w) / 2).toFixed(2)}px`;
      el.style.top = `${e.y}px`;
      el.style.transformOrigin = `${w / 2}px 0px`;
    } else {
      el.style.left = `${side === "right" ? width - MARGIN - e.x - w : MARGIN + e.x}px`;
      el.style.top = `${MARGIN + e.y}px`;
      // The scene scales about its outer top corner.
      el.style.transformOrigin = `${side === "right" ? w + e.x : -e.x}px ${-e.y}px`;
    }
    const settled = out === 0 && k > 0.9995 && g > 0.9995;
    el.style.transform = settled ? move() : move((1 - k) * fx + out * tx, (1 - k) * fy + (1 - g) * (reel ? 16 : 28) + out * ty,
      (0.965 + 0.035 * k) * (1.05 - 0.05 * g) * (1 - 0.03 * out));
    const surface = el.firstElementChild;
    if (!surface) continue;
    const opacity = fade * (1 - out);
    surface.style.opacity = opacity >= 0.999 ? "" : opacity.toFixed(4);
    const blur = (1 - fade) * 14 + out * 10;
    surface.style.filter = blur > 0.01 ? `blur(${blur.toFixed(2)}px)` : "";
    if (e.hl != null) surface.classList.toggle("selected", t >= place(e.shot, e.hl));
  }
}

/** When each scene enters, has fully landed and starts to leave, in output seconds, for the audits and sound effects. */
export function sceneWindows() {
  const scenes = new Map();
  for (const e of timed) {
    const key = `${e.shot}:${e.b}`;
    const s = scenes.get(key) ?? { shot: e.shot, enter: Infinity, last: 0, leave: e.out, still: 0, loop: false };
    s.enter = Math.min(s.enter, e.at);
    s.last = Math.max(s.last, e.at);
    // Live content (a counter, a switch) says when it stops, on the shot's clock; a loop never holds still.
    if (e.still != null) s.still = Math.max(s.still, place(e.shot, e.still));
    s.loop ||= Boolean(e.loop);
    scenes.set(key, s);
  }
  return [...scenes.entries()].map(([key, s]) => ({
    key, shot: s.shot, enter: s.enter, loop: s.loop, leave: s.leave, settled: Math.max(s.last + 1.15, s.enter + 1.4, s.still),
  }));
}
