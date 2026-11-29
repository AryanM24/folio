// Word timings as transcribers return them: some words have no length, some start before the last one ended.
// Captions need every word to last and never overlap, so both are repaired here, in order, without dropping a word.
export const MIN_WORD_SECONDS = 0.04;

/** Words with `start` and `end`, in the order given: each starts no earlier than the last ended and lasts 0.04 s or more. */
export function clampWords(words, minimum = MIN_WORD_SECONDS) {
  let prior = 0;
  return words.map((word) => {
    const start = Math.max(prior, word.start), end = Math.max(word.end, start + minimum);
    prior = end;
    return { ...word, start, end };
  });
}

const plain = (text) => String(text).toLowerCase().replace(/[^\p{L}\p{N}]+/gu, "");

/**
 * Hand-written caption breaks as [first, last] word indexes (inclusive, counted from 0). `phrases` is either such
 * ranges or strings whose words spell the transcript in order. Either must cover every word exactly once; anything
 * else throws with the place it went wrong, so a caption never silently loses or repeats a word.
 */
export function phraseRanges(words, phrases) {
  if (!Array.isArray(phrases) || !phrases.length) throw new Error("Caption phrases must be a non-empty list of strings or [first, last] word ranges");
  const text = (word) => word.word ?? word.text ?? "";
  const ranges = [];
  let next = 0;
  for (const [i, phrase] of phrases.entries()) {
    if (typeof phrase === "string") {
      const tokens = phrase.trim().split(/\s+/).filter((token) => plain(token));
      if (!tokens.length) throw new Error(`Caption phrase ${i} is empty`);
      for (const [j, token] of tokens.entries()) {
        const word = words[next + j];
        if (!word) throw new Error(`Caption phrase ${i} "${phrase}" runs past the last word of the transcript (${words.length} words)`);
        if (plain(text(word)) !== plain(token)) throw new Error(`Caption phrase ${i} "${phrase}" does not match the transcript at word ${next + j}: it says "${token}", the transcript says "${text(word)}"`);
      }
      ranges.push([next, next + tokens.length - 1]);
      next += tokens.length;
    } else {
      const [first, last] = Array.isArray(phrase) ? phrase : [];
      if (!Number.isInteger(first) || !Number.isInteger(last) || last < first) throw new Error(`Caption phrase ${i} must be text or a [first, last] word range`);
      if (first !== next) throw new Error(`Caption phrase ${i} starts at word ${first}; word ${next} ("${text(words[next] ?? {})}") is ${first > next ? "not covered" : "covered twice"}`);
      if (last >= words.length) throw new Error(`Caption phrase ${i} ends at word ${last}, past the last word (${words.length - 1})`);
      ranges.push([first, last]);
      next = last + 1;
    }
  }
  if (next !== words.length) throw new Error(`Caption phrases stop at word ${next - 1}; words ${next} to ${words.length - 1} ("${text(words[next])}" onwards) are not covered`);
  return ranges;
}
