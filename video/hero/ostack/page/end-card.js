// End card: the mark appears in a glass circle that widens into a pill as the name slides out beside it, and a
// glass caption with the call to action rises beneath, its words filling in one after another. It holds to the
// last frame: no fade to black.
import { BRAND } from "../edit/brand.js";
import { p, outCubic, glide, ease, move } from "../core/motion.js";

const escape = (value) => value.replace(/[&<>]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" })[c]);

export function renderEnd(host, t, plain) {
  host.replaceChildren();
  const el = document.createElement("div");
  el.className = `end-card${plain ? " plain" : ""}`;
  el.innerHTML = `<div class="end-pill">${BRAND.mark ? `<span class="mk"><img class="mark" src="/${BRAND.mark}" alt=""></span>` : ""}<span class="word">${escape(BRAND.name)}</span></div>
    <div class="end-cta"><span class="txt">${BRAND.cta.split(" ").map((w) => `<span>${escape(w)}</span>`).join(" ")}</span></div>`;
  host.appendChild(el);
  const pill = el.querySelector(".end-pill"), word = el.querySelector(".word"), cta = el.querySelector(".end-cta");
  const appear = p(t, 0.35, 0.7, outCubic), rise = p(t, 0.35, 1.2, glide), widen = BRAND.mark ? p(t, 1.05, 1.1, glide) : 1;
  const closed = 144, open = (BRAND.mark ? 144 : 0) + word.offsetWidth + (BRAND.mark ? 0 : 54);
  pill.style.width = `${(closed + (open - closed) * widen).toFixed(2)}px`;
  pill.style.opacity = appear >= 0.999 ? "" : appear.toFixed(4);
  pill.style.filter = appear < 0.999 ? `blur(${((1 - appear) * 12).toFixed(2)}px)` : "";
  pill.style.transform = `perspective(100px) translate3d(-50%, ${((1 - rise) * 40).toFixed(3)}px, 0) scale(${(0.9 + 0.1 * rise).toFixed(5)})`;
  word.style.opacity = BRAND.mark ? p(t, 1.35, 0.6, outCubic).toFixed(4) : "";
  word.style.transform = move((1 - p(t, 1.2, 1.0, glide)) * -26, 0);
  const c = p(t, 2.3, 1.1, glide), cf = p(t, 2.3, 0.5, outCubic);
  cta.style.opacity = cf >= 0.999 ? "" : cf.toFixed(4);
  cta.style.filter = cf < 0.999 ? `blur(${((1 - cf) * 10).toFixed(2)}px)` : "";
  cta.style.transform = `perspective(100px) translate3d(-50%, ${((1 - c) * 36).toFixed(3)}px, 0)`;
  [...el.querySelectorAll(".end-cta .txt > span")].forEach((span, i) => {
    span.style.opacity = (0.35 + 0.65 * p(t, 2.7 + i * 0.08, 0.5, ease)).toFixed(4);
  });
}

/** When the end card has fully settled (seconds from its start), for the stillness audit. */
export const endSettled = () => 2.7 + BRAND.cta.split(" ").length * 0.08 + 0.6;
