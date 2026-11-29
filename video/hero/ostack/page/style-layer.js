// Draws what edit/style.json asks for: styled captions and the header, sticker, progress and image overlays. Like the
// rest of the page it is rebuilt from scratch for every frame, so its pixels depend only on the time.
import { applyCase } from "../core/style.js";
import { clamp, outCubic, p } from "../core/motion.js";

const tint = (color, opacity) => `color-mix(in srgb, ${color} ${(opacity * 100).toFixed(1)}%, transparent)`;

// Fill, outline and shadow for a piece of text. `k` scales style pixels to this canvas.
function paint(el, { color, stroke, shadow, weight, family, letterSpacing }, k) {
  el.style.color = color;
  if (letterSpacing) el.style.letterSpacing = `${letterSpacing}em`;
  el.style.fontWeight = String(weight);
  if (family) el.style.fontFamily = `"${family}", var(--font), system-ui, sans-serif`;
  // The outline is drawn under the fill, so half its width shows and letters keep their shape.
  if (stroke?.width) { el.style.webkitTextStroke = `${(stroke.width * k).toFixed(2)}px ${stroke.color}`; el.style.paintOrder = "stroke fill"; }
  el.style.textShadow = shadow ? `0 ${(shadow.y * k).toFixed(2)}px ${(shadow.blur * k).toFixed(2)}px ${shadow.color}` : "none";
}
function plate(el, box, k) {
  if (!box) return;
  Object.assign(el.style, { background: tint(box.color, box.opacity), borderRadius: `${box.radius * k}px`, padding: `${box.padding * k}px ${box.padding * k * 1.5}px` });
}
// How an element arrives: opacity and a transform, from seconds since it appeared.
function arrive(enter, since) {
  if (enter.kind === "none" || !(enter.seconds > 0)) return { opacity: 1, scale: 1, y: 0 };
  const k = outCubic(clamp(since / enter.seconds));
  if (enter.kind === "pop") return { opacity: clamp(k * 2), scale: 0.8 + 0.2 * k, y: 0 };
  if (enter.kind === "slide") return { opacity: k, scale: 1, y: (1 - k) * 0.6 };
  return { opacity: k, scale: 1, y: 0 };
}
// A block centred on a canvas fraction, no wider than the safe area allows on its narrower side, or than `limit`
// (a fraction of the frame) when the style sets one.
function centred(el, position, safe, width, height, limit = null) {
  const x = position.x * width, half = Math.max(40, Math.min(x - safe.left, width - safe.right - x, limit ? limit * width / 2 : Infinity));
  Object.assign(el.style, { left: `${(x - half).toFixed(2)}px`, width: `${(half * 2).toFixed(2)}px`, top: `${(position.y * height).toFixed(2)}px` });
}
const pose = (el, { opacity, scale, y }, size, rotate = 0) => {
  el.style.opacity = opacity >= 0.9999 ? "" : opacity.toFixed(4);
  el.style.transform = `translate3d(0, calc(-50% + ${(y * size).toFixed(3)}px), 0)${scale === 1 ? "" : ` scale(${scale.toFixed(5)})`}${rotate ? ` rotate(${rotate}deg)` : ""}`;
};

/** The caption on screen at `t`. A caption holds through a short gap to the next one, so words never blink off. */
export function styledCaptionAt(phrases, t) {
  for (const [i, phrase] of phrases.entries()) {
    const next = phrases[i + 1];
    const end = next && next.shot === phrase.shot ? Math.min(next.start, phrase.end + 0.25) : phrase.end;
    if (t >= phrase.start && t < end) return phrase;
  }
  return null;
}

export function renderStyledCaptions(host, phrases, t, captions, { k, safe, width, height }) {
  host.replaceChildren();
  const phrase = captions.enabled ? styledCaptionAt(phrases, t) : null;
  if (!phrase) return;
  const block = document.createElement("div"), line = document.createElement("span");
  block.className = "cap";
  line.className = "cap-line";
  centred(block, captions.position, safe, width, height, captions.width);
  paint(line, { ...captions, weight: captions.font.weight, family: captions.font.family }, k);
  line.style.lineHeight = String(captions.lineHeight);
  // Left-aligned captions fill the first line before wrapping, as the phone apps do; centred ones balance their lines.
  if (captions.align === "left") Object.assign(line.style, { textAlign: "left", textWrap: "wrap" });
  plate(line, captions.box, k);
  const cased = applyCase(phrase.words.map((word) => word.text), captions.case, phrase.opens);
  const texts = captions.punctuation ? cased : cased.map((word) => word.replace(/[.,!?;:…]+$/u, "") || word);
  // The word being spoken stays marked until the next one starts.
  const spoken = phrase.words.findLastIndex((word) => t >= word.start);
  const { mode, color, scale } = captions.active;
  for (const [i, word] of phrase.words.entries()) {
    if (i) line.appendChild(document.createTextNode(" "));
    const span = document.createElement("span");
    span.className = "cap-word";
    span.textContent = texts[i];
    if (i === spoken && mode !== "none") {
      if (mode === "color") span.style.color = color;
      if (mode === "underline") Object.assign(span.style, { textDecoration: "underline", textDecorationColor: color, textDecorationThickness: ".08em", textUnderlineOffset: ".12em" });
      if (mode === "box") Object.assign(span.style, { background: color, boxShadow: `0 0 0 .1em ${color}`, borderRadius: ".12em" });
    }
    // Karaoke fill: what has been said is solid, what is still to come is dimmed.
    if (mode === "fill" && i > spoken) span.style.opacity = String(captions.active.dim);
    line.appendChild(span);
  }
  block.appendChild(line);
  host.appendChild(block);
  // Fit two lines inside the safe width: long words shrink the caption instead of spilling or failing the render.
  let size = captions.size * k;
  const pad = captions.box ? captions.box.padding * k * 2 : 0;
  const fits = () => line.offsetWidth <= block.clientWidth + 1 && (line.offsetHeight - pad) / (size * captions.lineHeight) < 2.5;
  line.style.fontSize = `${size}px`;
  while (size > captions.size * k * 0.5 && !fits()) { size -= 1; line.style.fontSize = `${size}px`; }
  if (captions.box || captions.align === "left") {
    // A wrapped line fills the whole width; pull it in to the widest line of words, so a box hugs the text and
    // left-aligned lines sit as one centred block.
    const rects = [...line.querySelectorAll(".cap-word")].map((word) => word.getBoundingClientRect());
    const text = Math.max(...rects.map((r) => r.right)) - Math.min(...rects.map((r) => r.left));
    line.style.width = `${(text + (captions.box ? captions.box.padding * k * 3 : 0) + 2).toFixed(2)}px`;
  }
  // The spoken word grows last, after the caption is measured, so the size and box never follow the growth.
  const grow = mode === "none" ? 1 : scale > 1 ? scale : mode === "scale" ? 1.15 : 1;
  if (grow !== 1 && spoken >= 0) line.querySelectorAll(".cap-word")[spoken].style.transform = `scale(${(1 + (grow - 1) * p(t, phrase.words[spoken].start, 0.08)).toFixed(5)})`;
  pose(block, arrive(captions.enter, t - phrase.start), size);
}

export function renderStyleOverlays(host, overlays, t, total, { k, safe, width, height, family }) {
  host.replaceChildren();
  for (const overlay of overlays) {
    if (t < overlay.at || t >= overlay.end) continue;
    const block = document.createElement("div");
    block.className = `sov sov-${overlay.kind}`;
    if (overlay.kind === "progress") {
      // A bar that fills across the safe width as the video plays.
      const y = overlay.position.y * height, h = overlay.size * k;
      Object.assign(block.style, { left: `${safe.left}px`, top: `${(y - h / 2).toFixed(2)}px`, height: `${h}px`, borderRadius: `${h / 2}px`,
        width: `${((width - safe.left - safe.right) * clamp(t / total)).toFixed(2)}px`, background: overlay.color });
      host.appendChild(block);
      continue;
    }
    centred(block, overlay.position, safe, width, height, overlay.width);
    const body = document.createElement(overlay.kind === "image" ? "img" : "span");
    if (overlay.kind === "image") { body.src = `/${overlay.file}`; body.alt = ""; body.style.width = `${overlay.size * k}px`; }
    else {
      body.className = "sov-text";
      Object.assign(body.style, { fontSize: `${overlay.size * k}px`, lineHeight: String(overlay.lineHeight) });
      paint(body, { ...overlay, weight: overlay.font?.weight ?? overlay.weight, family: overlay.font?.family ?? family }, k);
      plate(body, overlay.box, k);
      if (overlay.lines) {
        // Every line is laid out from the first frame, so the stack never shifts as lines arrive.
        for (const line of overlay.lines) {
          const row = document.createElement("span");
          row.className = "sov-row";
          row.textContent = line.text.trim() ? line.text : "\u00a0";
          const { opacity, y } = arrive(overlay.enter, t - line.at);
          if (t < line.at) row.style.visibility = "hidden";
          else { row.style.opacity = opacity >= 0.9999 ? "" : opacity.toFixed(4); row.style.transform = `translate3d(0, ${(y * overlay.size * k).toFixed(3)}px, 0)`; }
          body.appendChild(row);
        }
      } else body.textContent = overlay.text.replaceAll("|", "\n");
    }
    block.appendChild(body);
    host.appendChild(block);
    pose(block, overlay.lines ? { opacity: 1, scale: 1, y: 0 } : arrive(overlay.enter, t - overlay.at), overlay.size * k, overlay.rotate);
  }
}
