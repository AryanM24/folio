// Headlines with a measured "Vertical Slide": each line rises about 145px on a strong ease-out, reaches full
// brightness within a few frames (the second line 0.1s behind), holds perfectly still, then lifts about 70px
// over up to 0.9s and fades through the second half of that. Rebuilt from scratch on every frame. They sit low on
// the open side (left, right, center), or centred at the top of a reel (top).
import { HEADLINES } from "../edit/timeline.js";
import { p, outCubic, expoOut, ease, move } from "../core/motion.js";

const escape = (value) => value.replace(/[&<>]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" })[c]);

export function renderHeadlines(host, t) {
  host.replaceChildren();
  for (const hl of HEADLINES) {
    if (t < hl.at || t >= hl.end) continue;
    const el = document.createElement("div");
    el.className = `headline ${hl.side}${hl.hook ? " hook" : ""}`;
    // A real credibility mark (a file in media/) can sit before the first line, sized to the cap height.
    const mark = hl.logo ? `<img class="inline-mark" src="/${hl.logo}" alt="">` : "";
    el.innerHTML = hl.lines.map((line, i) => `<div class="line">${i === 0 ? mark : ""}${escape(line)}</div>`).join("");
    host.appendChild(el);
    // Short headlines compress the exit so it never collides with the entrance.
    const exitDur = Math.min(0.9, Math.max(0.55, hl.end - hl.at - 1.4));
    [...el.children].forEach((line, i) => {
      const a = hl.at + i * 0.1;
      const rise = p(t, a, 1.1, expoOut), appear = p(t, a, 0.18, outCubic);
      const exitAt = hl.end - exitDur - 0.05 + i * 0.05;
      const lift = p(t, exitAt, exitDur, ease), vanish = p(t, exitAt + exitDur * 0.35, exitDur * 0.65, ease);
      const opacity = appear * (1 - vanish);
      line.style.opacity = opacity >= 0.9999 ? "" : opacity.toFixed(4);
      line.style.transform = move(0, (1 - rise) * 145 - lift * 70);
    });
  }
}
