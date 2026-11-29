// Caption placement is derived from time and the shared timeline. No prior frame or animation clock is retained.
import { clampWords, phraseRanges } from "../core/words.js";

const EPSILON = 1e-7;

// A group's words are timed on its shot's source clock, on the output clock (`shot: null`), or, with
// `clock: "shot"`, in seconds from the start of the shot: the clock of a replacement speech track.
// A group may carry hand-written `phrases` (strings or [first, last] word ranges) that replace automatic grouping.
// Every caption word on the output clock, clamped so none is empty or overlaps the last. Words cut out of a clip are
// kept (`kept: false`), placed on the cut, so { word: n } anchors count the whole script.
export function scriptWords(groups, timeline) {
  const words = [];
  for (const group of groups) {
    const shot = group.shot == null ? null : timeline.SHOT[group.shot];
    if (group.shot != null && !shot) throw new Error(`Caption shot "${group.shot}" is not on the timeline`);
    if (!Array.isArray(group.words)) throw new Error("Caption groups need a words array");
    const timed = group.words.map((word) => ({ text: String(word.word ?? word.text ?? "").trim(), start: Number(word.start), end: Number(word.end) }));
    if (timed.some((word) => !word.text || !Number.isFinite(word.start) || !Number.isFinite(word.end) || word.start < 0)) {
      throw new Error("Caption words need text and start/end times in seconds");
    }
    if (group.clock === "shot" && !shot) throw new Error('Caption groups with clock "shot" need a shot');
    const local = group.clock === "shot";
    const owner = group.phrases ? phraseRanges(timed, group.phrases).flatMap(([first, last], n) => Array.from({ length: last - first + 1 }, () => `${groups.indexOf(group)}:${n}`)) : null;
    for (const [i, { text, start, end }] of clampWords(timed).entries()) {
      const at = local ? shot.at + start : shot ? Math.max(shot.at, timeline.place(shot.id, start)) : start;
      const until = local ? Math.min(shot.end, shot.at + end) : shot ? Math.min(shot.end, timeline.place(shot.id, end)) : Math.min(timeline.TOTAL, end);
      const kept = until > at && (local || !shot || timeline.kept(shot.id, (start + end) / 2));
      words.push({ text, start: at, end: until, shot: shot?.id ?? null, kept, ...(owner ? { phrase: owner[i] } : {}) });
    }
  }
  return words.sort((a, b) => a.start - b.start || a.end - b.end);
}

// Words that carry a hand-written phrase are grouped by it and nothing else. Otherwise
// captions break after `maxWords` words, before a caption would pass `maxChars` characters, at a sentence end, at a
// pause longer than `gap` seconds and at every shot change.
export function compileCaptions(groups, timeline, { maxWords = 3, maxChars = null, gap = 0.45 } = {}) {
  const words = scriptWords(groups, timeline).filter((word) => word.kept).map(({ kept, ...word }) => word);
  for (let i = 1; i < words.length; i++) {
    if (words[i].start < words[i - 1].end - EPSILON) throw new Error("Caption groups overlap on the output timeline");
  }
  const phrases = [];
  let chars = 0;
  for (const [i, word] of words.entries()) {
    const last = phrases.at(-1), previous = last?.words.at(-1);
    const full = last && (last.words.length >= maxWords || (maxChars != null && chars + 1 + word.text.length > maxChars));
    const written = word.phrase !== undefined || previous?.phrase !== undefined;
    if (!last || (written ? word.phrase !== previous.phrase : full || last.shot !== word.shot || word.start - previous.end > gap || /[.!?]$/.test(previous.text))) {
      // `opens`: this caption starts a sentence (sentence case capitalises it).
      phrases.push({ start: word.start, end: word.end, shot: word.shot, words: [word], opens: i === 0 || /[.!?]$/.test(words[i - 1].text) });
      chars = word.text.length;
    } else {
      last.words.push(word);
      last.end = word.end;
      chars += 1 + word.text.length;
    }
  }
  return phrases;
}

export function captionAt(phrases, t) {
  return phrases.find((phrase) => t >= phrase.start && t < phrase.end) ?? null;
}

export function renderCaptions(host, phrases, t, width, height) {
  host.replaceChildren();
  const phrase = captionAt(phrases, t);
  if (!phrase) return;
  const line = document.createElement("div");
  line.className = "ugc-caption";
  const portrait = height > width;
  const left = Math.max(24, width * 0.067), right = portrait ? Math.max(24, width * 0.12) : left;
  Object.assign(line.style, {
    left: `${left}px`, right: `${right}px`, bottom: `${Math.max(48, height * (portrait ? 0.19 : 0.1))}px`,
    fontSize: `${Math.min(66, width * 0.056)}px`,
  });
  for (const [i, word] of phrase.words.entries()) {
    if (i) line.appendChild(document.createTextNode(" "));
    const span = document.createElement("span");
    span.className = `ugc-caption-word${t >= word.start && t < word.end ? " active" : ""}`;
    span.textContent = word.text;
    line.appendChild(span);
  }
  host.appendChild(line);
  // Long technical terms must fit without truncating the transcript or pushing a third line over the safe area.
  let size = parseFloat(line.style.fontSize);
  const minimum = Math.max(14, Math.min(40, width * 0.035));
  while (size > minimum && (line.scrollWidth > line.clientWidth + 1 || line.scrollHeight > size * 1.2 * 2 + 2)) {
    size = Math.max(minimum, size - 1);
    line.style.fontSize = `${size}px`;
  }
  if (line.scrollWidth > line.clientWidth + 1 || line.scrollHeight > size * 1.2 * 2 + 2) {
    throw new Error("Caption text does not fit two lines; shorten the phrase or adjust the caption layout");
  }
}
