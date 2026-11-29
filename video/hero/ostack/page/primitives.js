// Building blocks for glass components. Each returns markup; page/overlays.js applies the motion.
// Logos and images are real files under media/ (the product's own, or the brands it works with). Never draw mock
// windows, title bars or invented UI.
import { BRAND } from "../edit/brand.js";
import { p, glide, outCubic, move } from "../core/motion.js";

const src = (path) => (path.startsWith("/") || path.startsWith("http") ? path : `/${path}`);
const text = (value) => String(value).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);

// A real logo on a glass tile.
export const tile = (path, size = 96) =>
  `<span class="tile" style="width:${size}px;height:${size}px;border-radius:${size * 0.24}px"><img src="${src(path)}" alt=""></span>`;
// Logo (optional) + title + secondary line + something on the right (a pill, a check, a switch).
export const row = ({ lead = "", title, sub = "", right = "" }) =>
  `<div class="glass row">${lead}<span class="txt"><b>${text(title)}</b>${sub ? `<em>${text(sub)}</em>` : ""}</span>${right}</div>`;
// A price, count or state in a near-white pill. Use real numbers that add up across the video.
export const pill = (value) => `<span class="pill">${text(value)}</span>`;
export const bigPill = (value) => `<div class="glass big-pill"><span class="count">${text(value)}</span></div>`;
// One big number and what it means.
export const stat = (big, caption) => `<div class="glass stat"><span class="big">${text(big)}</span><span class="cap">${text(caption)}</span></div>`;
// A cropped real screenshot or product image on glass (from output/ui/ or media/).
export const image = (path) => `<div class="glass" style="padding:14px"><img class="shot-img" src="${src(path)}" alt=""></div>`;
export const check = `<svg viewBox="0 0 20 20" class="ck"><circle cx="10" cy="10" r="10" fill="#34C759"/><path d="M5.6 10.4l2.9 2.8 6-6.1" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
export const toggle = `<span class="switch"><i></i></span>`;
// update() for a piece holding a switch: it flips on at `at` (seconds from the shot start).
export const flip = (at) => (el, t) => {
  const k = p(t, at, 0.45, glide), sw = el.querySelector(".switch");
  if (!sw) return;
  sw.style.background = `rgba(${Math.round(255 - 203 * k)}, ${Math.round(255 - 56 * k)}, ${Math.round(255 - 166 * k)}, ${(0.28 + 0.62 * k).toFixed(3)})`;
  sw.firstElementChild.style.transform = `translate3d(${(k * 40).toFixed(2)}px, 0, 0)`;
};
// update() for a piece holding .count: counts up to `to` from `at` over `d` seconds, then holds still.
export const countUp = (to, at, d = 0.9, format = (n) => n.toLocaleString("en-US")) => (el, t) => {
  const node = el.querySelector(".count");
  if (node) node.textContent = format(Math.round(to * p(t, at, d)));
};

// Checked chips that land one by one on their words (Sent, Replied). Pair with reveal(".k0", at) and friends.
export const chips = (lead, labels) =>
  `<div class="glass row chips">${lead}${labels.map((label, i) => `<span class="pill k${i}">${check}${text(label)}</span>`).join("")}</div>`;
// update() that fades and lifts children into a held card, each at its own output time: reveal([[".k0", at0], [".k1", at1]]).
export const reveal = (items) => (el, t) => {
  for (const [selector, at] of items) {
    const node = el.querySelector(selector);
    if (!node) continue;
    node.style.opacity = p(t, at, 0.3, outCubic).toFixed(4);
    node.style.transform = move(0, (1 - p(t, at, 0.5, glide)) * 18);
  }
};
// The reel's call to action: a glass capsule that widens from the mark into a link. Pair with widen(at).
export const capsule = (link) =>
  `<div class="glass capsule">${BRAND.mark ? `<img class="cm" src="${src(BRAND.mark)}" alt="">` : ""}<span class="cw">${text(link)}</span></div>`;
export const widen = (at) => (el, t) => {
  const cap = el.querySelector(".capsule"), word = cap?.querySelector(".cw");
  if (!cap || !word) return;
  const closed = 136, open = 22 + (BRAND.mark ? 92 + 24 : 0) + word.offsetWidth + 22;
  cap.style.width = `${(closed + (open - closed) * p(t, at + 0.55, 1.1, glide)).toFixed(2)}px`;
  word.style.opacity = p(t, at + 0.75, 0.5, outCubic).toFixed(4);
  word.style.transform = move((1 - p(t, at + 0.7, 1.0, glide)) * -26, 0);
};
// A checked closing claim (Entirely free), usually under the capsule.
export const claim = (value) => `<div class="glass claim">${check}${text(value)}</div>`;
