import type { LyricSinger } from '../../models/spotify.ts';
/**
 * The lyrics editor's data: a list of rows, each a line with an optional time. Everything the
 * editor does to lyrics is a function from rows to rows, so it can be tested without a browser.
 */

/** One word of a line with its own time, from aligning the lyrics to the audio. */
export type AlignedWord = { start: number; end: number; text: string };

/**
 * A lyric line. `words` and `guess` come from aligning to the audio and describe this exact time and
 * text, so any edit to either drops them (see setTime, setText).
 */
export type Row = { lyricId?: string; end?: number | null; singer?: LyricSinger | null; role?: 'lead' | 'background'; id: number; time: number | null; text: string; words?: AlignedWord[]; guess?: boolean };
export type Parsed = { rows: Row[]; headers: string[] };

let lastId = 0;
export const newId = () => ++lastId;
export const newRow = (text = '', time: number | null = null): Row => ({ id: newId(), time, text });

const pad2 = (n: number) => String(n).padStart(2, '0');

/** `mm:ss.xx`, in centiseconds, which is the precision lyric files carry. */
export function formatTime(seconds: number): string {
  const cs = Math.round(Math.max(0, seconds) * 100);
  return `${pad2(Math.floor(cs / 6000))}:${pad2(Math.floor((cs % 6000) / 100))}.${pad2(cs % 100)}`;
}

/** "1:05.5", "01:05.50" and "65.5" all mean the same time; anything else is null. */
export function parseTime(input: string): number | null {
  const text = input.trim();
  const withMinutes = /^(\d+):([0-5]?\d(?:[.:]\d{1,3})?)$/.exec(text);
  if (withMinutes) {
    return Math.round((Number(withMinutes[1]) * 60 + Number(withMinutes[2].replace(':', '.'))) * 100) / 100;
  }
  if (/^\d+(?:\.\d+)?$/.test(text)) return Math.round(Number(text) * 100) / 100;
  return null;
}

const LEADING_TAGS = /^((?:\[\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?\])+)(.*)$/;
const ONE_TAG = /\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]/g;
const HEADER = /^\[[A-Za-z]{2,}:[^\]]*\]$/;

/**
 * Read LRC text. `[ar:Artist]` style headers are set aside, a line with several time tags becomes
 * a row per tag, and a line with no tag becomes an untimed row (plain lyrics pasted in).
 */
export function parseLrc(content: string): Parsed {
  const rows: Row[] = [];
  const headers: string[] = [];
  for (const raw of content.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line) continue;
    if (HEADER.test(line)) {
      headers.push(line);
      continue;
    }
    const m = LEADING_TAGS.exec(line);
    if (!m) {
      rows.push(newRow(line));
      continue;
    }
    const text = m[2].trim();
    for (const tag of m[1].matchAll(ONE_TAG)) {
      rows.push(newRow(text, parseTime(`${tag[1]}:${tag[2]}`)));
    }
  }
  return { rows, headers };
}

/** Rows ordered by time (stable); untimed rows keep their place after the row before them. */
export function sortRows(rows: Row[]): Row[] {
  const out: { row: Row; key: number; at: number }[] = [];
  let carried = -1; // an untimed row sorts with the timed row above it
  rows.forEach((row, at) => {
    if (row.time !== null) carried = row.time;
    out.push({ row, key: row.time ?? carried, at });
  });
  return out.sort((a, b) => a.key - b.key || a.at - b.at).map((o) => o.row);
}

/** The LRC text for these rows. Untimed rows are written as bare text: not valid LRC until timed. */
export function formatLrc(rows: Row[], headers: string[] = [], sort = false): string {
  const ordered = sort ? sortRows(rows) : rows;
  const body = ordered.map((r) => (r.time === null ? r.text : `[${formatTime(r.time)}]${r.text}`));
  return [...headers, ...body].join('\n');
}

/** The row being sung at `now`: the latest-timed row that has started. -1 before the first. */
export function activeIndex(rows: Row[], now: number): number {
  let best = -1;
  rows.forEach((row, i) => {
    if (row.time !== null && row.time <= now && (best === -1 || row.time >= (rows[best].time as number))) best = i;
  });
  return best;
}

/** How long a word stays lit after its end: a held word is still being sung, and a gap between words is not a flicker. */
const WORD_LINGER_S = 0.3;

/** Which word of a timed line is being sung at `now` (its index in `row.words`), if any. */
export function activeWord(row: Row, now: number): number | undefined {
  const words = row.words;
  if (!words?.length) return undefined;
  let found: number | undefined;
  words.forEach((w, k) => {
    if (w.start <= now && now < Math.max(w.end, w.start) + WORD_LINGER_S && (found === undefined || w.start >= words[found].start)) found = k;
  });
  return found;
}

export type Problems = { untimed: number; outOfOrder: Set<number> };

/** What stops these rows being saved (untimed) or looks like a mistake (earlier than the row above). */
export function problems(rows: Row[]): Problems {
  const outOfOrder = new Set<number>();
  let latest = -Infinity;
  let untimed = 0;
  rows.forEach((row, i) => {
    if (row.time === null) {
      untimed++;
      return;
    }
    if (row.time < latest) outOfOrder.add(i);
    latest = Math.max(latest, row.time);
  });
  return { untimed, outOfOrder };
}

const round2 = (n: number) => Math.round(n * 100) / 100;

/** The row without what only held for its old time or text. */
const forgetAlignment = (r: Row): Row => {
  const { words: _words, guess: _guess, end: _end, ...rest } = r;
  return rest;
};

/**
 * The row at a new time. Its words move with it, so a line that is put somewhere else keeps how it is
 * sung; only a line that is no longer timed (or was never) has none to keep. A guessed time stops being
 * a guess once a person has chosen it.
 */
const retime = (r: Row, time: number | null): Row => {
  const { guess: _guess, ...rest } = r;
  const end = r.end != null && time !== null && r.time !== null ? round2(r.end + time - r.time) : undefined;
  if (time === null || r.time === null || !r.words) {
    const { words: _words, ...bare } = rest;
    return { ...bare, time, end };
  }
  const moved = round2(time - r.time);
  return { ...rest, time, end, words: r.words.map((w) => ({ ...w, start: round2(w.start + moved), end: round2(w.end + moved) })) };
};

export const setTime = (rows: Row[], i: number, time: number | null): Row[] =>
  rows.map((r, j) => {
    if (j !== i) return r;
    const next = time === null ? null : round2(Math.max(0, time));
    return next === r.time ? r : retime(r, next);
  });

export const setText = (rows: Row[], i: number, text: string): Row[] =>
  rows.map((r, j) => (j === i && text !== r.text ? { ...forgetAlignment(r), text } : r));

export const nudge = (rows: Row[], i: number, delta: number): Row[] =>
  rows.map((r, j) =>
    j === i && r.time !== null ? retime(r, round2(Math.max(0, r.time + delta))) : r
  );

/** Move every timed line by `delta` seconds (never before zero). Words move with their line. */
export const shiftAll = (rows: Row[], delta: number): Row[] =>
  rows.map((r) => {
    if (r.time === null) return r;
    const time = round2(Math.max(0, r.time + delta));
    const moved = round2(time - r.time); // less than `delta` when the line was held at zero
    return {
      ...r,
      time,
      ...(r.end != null ? { end: round2(r.end + moved) } : {}),
      ...(r.words ? { words: r.words.map((w) => ({ ...w, start: round2(w.start + moved), end: round2(w.end + moved) })) } : {}),
    };
  });

const MIN_WORD_S = 0.05;

/**
 * One word's start and/or end changed by hand. Only that word moves: a time before zero is held
 * at zero, and an end at or before the start is pushed just past it.
 */
export function editWord(words: AlignedWord[], k: number, change: { start?: number; end?: number }): AlignedWord[] {
  return words.map((w, j) => {
    if (j !== k) return w;
    const start = round2(Math.max(0, change.start ?? w.start));
    let end = round2(Math.max(0, change.end ?? w.end));
    if (end <= start) end = round2(start + MIN_WORD_S);
    return { ...w, start, end };
  });
}

/**
 * One word's text changed by hand. It keeps its time and the spacing around it. A word's text includes its
 * punctuation ("Hello," is one word), so that is edited with it. Typing a space splits it in two (or more),
 * which share the old time by length.
 * Returns null when there is nothing left of the word (an empty word is not a correction).
 */
export function renameWord(words: AlignedWord[], k: number, text: string): AlignedWord[] | null {
  const word = words[k];
  const core = text.trim();
  if (!word || !core) return null;
  const lead = word.text.match(/^\s*/)![0];
  const trail = word.text.match(/\s*$/)![0];
  if (core === word.text.trim()) return words;

  const parts = core.split(/\s+/);
  if (parts.length === 1) return words.map((w, j) => (j === k ? { ...w, text: lead + core + trail } : w));

  // several words now: the time is shared in proportion to how much was typed for each
  const lengths = parts.map((p) => Math.max(1, [...p].length));
  const total = lengths.reduce((a, b) => a + b, 0);
  let spent = 0;
  const pieces = parts.map((part, n) => {
    const start = n === 0 ? word.start : round2(word.start + ((word.end - word.start) * spent) / total);
    spent += lengths[n];
    const end = n === parts.length - 1 ? word.end : round2(word.start + ((word.end - word.start) * spent) / total);
    const last = n === parts.length - 1;
    return { start, end, text: (n === 0 ? lead : '') + part + (last ? trail : ' ') };
  });
  return [...words.slice(0, k), ...pieces, ...words.slice(k + 1)];
}

/**
 * The row with one of its words renamed (see `renameWord`) and its text following. The line's own time and
 * the other words' timing stay, which is the point: changing the text of the line instead forgets them all.
 */
export function renameWordInRow(rows: Row[], i: number, k: number, text: string): Row[] {
  const row = rows[i];
  const renamed = row?.words ? renameWord(row.words, k, text) : null;
  if (!row || !row.words || !renamed || renamed === row.words) return rows;
  const before = row.words.map((w) => w.text).join('');
  const after = renamed.map((w) => w.text).join('');
  // the line's text is the words put back together; if it has drifted from them, only the word's own letters change
  const oldCore = row.words[k].text.trim();
  const newCore = text.trim();
  const lineText = before.trim() === row.text.trim() ? after.trim() : row.text.replace(oldCore, newCore);
  return rows.map((r, j) => (j === i ? { ...r, words: renamed, text: lineText } : r));
}

/** Slide one word earlier or later, keeping its length. */
export const nudgeWord = (words: AlignedWord[], k: number, delta: number): AlignedWord[] => {
  const w = words[k];
  if (!w) return words;
  const start = round2(Math.max(0, w.start + delta));
  return editWord(words, k, { start, end: round2(start + (w.end - w.start)) });
};

/** The words that start before the word above them: a mistake to point out, not to refuse. */
export const wordsOutOfOrder = (words: AlignedWord[]): Set<number> => {
  const bad = new Set<number>();
  words.forEach((w, k) => {
    if (k > 0 && w.start < words[k - 1].start) bad.add(k);
  });
  return bad;
};

/** The row with its words replaced by hand. The line's own time and text stay as they are. */
export const setWords = (rows: Row[], i: number, words: AlignedWord[]): Row[] =>
  rows.map((r, j) => (j === i ? { ...r, words, end: words.length ? Math.max(...words.map((w) => w.end)) : undefined } : r));

// ---- tapping words in while the song plays -----------------------------------------------

/** A word whose end is not known yet lasts this long; the next tap replaces it. */
const OPEN_WORD_S = 0.3;
/** The last word of a line ends at the next line's first tap, but a line is not held through a long break. */
const LAST_WORD_MAX_S = 1.5;

const CJK = /[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af\uf900-\ufaff]/;

/**
 * The words of a line, as they are tapped in: each Chinese, Japanese or Korean character is a word, and so is each
 * run of other letters. Punctuation stays with the word before it and spaces with the word they follow, so putting
 * the words back together gives the line.
 */
export function splitWords(text: string): string[] {
  const out: string[] = [];
  let pending = '';
  const chars = [...text.trim()];
  for (let n = 0; n < chars.length; n++) {
    const c = chars[n];
    const last = out.length - 1;
    if (CJK.test(c)) {
      out.push(pending + c);
      pending = '';
    } else if (/\s/.test(c) || (!/[\p{L}\p{N}]/u.test(c) && c !== "'" && c !== '’')) {
      // a space or punctuation ends up on the word before; at the start of the line it waits for the first word
      if (last >= 0) out[last] += c;
      else pending += c;
    } else if (last >= 0 && !CJK.test(chars[n - 1]) && /[\p{L}\p{N}'’]/u.test(chars[n - 1])) {
      out[last] += c; // the next letter of a word already begun
    } else {
      out.push(pending + c);
      pending = '';
    }
  }
  return out;
}

/** Where the next tap goes: the first word of the first line from `i` that has any. */
export function firstWordFrom(rows: Row[], i: number): { i: number; k: number } | null {
  for (let j = Math.max(0, i); j < rows.length; j++) if (splitWords(rows[j].text).length) return { i: j, k: 0 };
  return null;
}

/** The word after (i, k) in the lyrics, or null at the end. */
export function nextWord(rows: Row[], i: number, k: number): { i: number; k: number } | null {
  if (k + 1 < splitWords(rows[i]?.text ?? '').length) return { i, k: k + 1 };
  return firstWordFrom(rows, i + 1);
}

/** The word before (i, k), or null at the start. */
export function prevWord(rows: Row[], i: number, k: number): { i: number; k: number } | null {
  if (k > 0) return { i, k: k - 1 };
  for (let j = i - 1; j >= 0; j--) {
    const n = splitWords(rows[j].text).length;
    if (n) return { i: j, k: n - 1 };
  }
  return null;
}

/**
 * Word `k` of line `i` is sung at `time`. The word before it ends there (the last word of the line before ends
 * there too, unless that is a long way off), and the line starts when its first word does. Words after it wait
 * for their own taps, so tapping a line again from a word replaces whatever came after.
 */
export function tapWord(rows: Row[], i: number, k: number, time: number): Row[] {
  const row = rows[i];
  const tokens = row ? splitWords(row.text) : [];
  if (!row || k >= tokens.length) return rows;
  const at = round2(Math.max(0, time));
  const open = round2(at + OPEN_WORD_S);

  const kept = row.words && row.words.length === tokens.length && row.words.every((w, n) => w.text.trim() === tokens[n].trim()) && k > 0;
  const base: AlignedWord[] = kept ? row.words! : tokens.map((text) => ({ text, start: at, end: open }));
  const words = base.map((w, n) => {
    if (n < k) return n === k - 1 ? { ...w, end: round2(Math.max(w.start + MIN_WORD_S, at)) } : w;
    return n === k ? { ...w, start: at, end: open } : { ...w, start: open, end: open };
  });

  return rows.map((r, j) => {
    if (j === i) return { ...r, time: k === 0 ? at : r.time, words, end: Math.max(...words.map((w) => w.end)), guess: undefined };
    if (k === 0 && j === lastLineWithWordsBefore(rows, i) && r.words?.length) {
      const w = r.words;
      const final = w[w.length - 1];
      const end = round2(Math.max(final.start + MIN_WORD_S, Math.min(at, final.start + LAST_WORD_MAX_S)));
      const next = [...w.slice(0, -1), { ...final, end }];
      return { ...r, words: next, end: Math.max(...next.map((x) => x.end)) };
    }
    return r;
  });
}

/**
 * Word `k` of line `i` starts at `time`: only that word moves (keeping its length), the word before it ends
 * there, and the other words stay as they are, so a word that was off can be fixed without redoing the line.
 * A line whose words are not timed yet is timed from this word on, like `tapWord`.
 */
export function stampWord(rows: Row[], i: number, k: number, time: number): Row[] {
  const row = rows[i];
  const tokens = row ? splitWords(row.text) : [];
  if (!row || k >= tokens.length) return rows;
  const words = row.words;
  if (!words || words.length !== tokens.length || !words.every((w, n) => w.text.trim() === tokens[n].trim())) return tapWord(rows, i, k, time);

  const at = round2(Math.max(0, time));
  const next = words.map((w, n) => {
    if (n === k) return { ...w, start: at, end: round2(at + Math.max(w.end - w.start, w.end > w.start ? 0 : OPEN_WORD_S, MIN_WORD_S)) };
    if (n === k - 1) return { ...w, end: round2(Math.max(w.start + MIN_WORD_S, at)) };
    return w;
  });
  const first = next[0].start;
  return rows.map((r, j) => (j === i ? { ...r, time: k === 0 ? first : r.time, words: next, end: Math.max(...next.map((x) => x.end)), guess: undefined } : r));
}

const lastLineWithWordsBefore = (rows: Row[], i: number): number => {
  for (let j = i - 1; j >= 0; j--) if (splitWords(rows[j].text).length) return j;
  return -1;
};

export function insertAfter(rows: Row[], i: number, row: Row = newRow()): Row[] {
  return [...rows.slice(0, i + 1), row, ...rows.slice(i + 1)];
}

export const removeAt = (rows: Row[], i: number): Row[] => rows.filter((_, j) => j !== i);

/** Plain lyrics: a row per non-empty line, none of them timed yet. */
export const splitPlain = (text: string): Row[] =>
  text.split(/\r?\n/).map((l) => l.trim()).filter(Boolean).map((l) => newRow(l));

/**
 * Paste several lines into the text of row `i` (replacing the selection start..end): the first line joins
 * what was before the caret, the last joins what was after it, and the lines between become new rows.
 * Lines carrying `[mm:ss]` tags keep their times. Returns null when the paste is not multi-line.
 */
export function pasteLines(rows: Row[], i: number, start: number, end: number, pasted: string): { rows: Row[]; focus: number } | null {
  const lines = parseLrc(pasted).rows;
  if (lines.length < 2 || !rows[i]) return null;
  const row = rows[i];
  const before = row.text.slice(0, start);
  const after = row.text.slice(end);
  const last = lines.length - 1;
  const head = forgetAlignment({ ...row, text: before + lines[0].text });
  if (lines[0].time !== null && before.trim() === '') head.time = lines[0].time;
  const tail = lines.slice(1).map((l, k) => (k === last - 1 ? { ...l, text: l.text + after } : l));
  return { rows: [...rows.slice(0, i), head, ...tail, ...rows.slice(i + 1)], focus: tail[tail.length - 1].id };
}

/**
 * Every line's text through `fn` (a script conversion, say). A line whose words still add up to its text keeps
 * them: the converted line is cut back into words of the same lengths, so their timing stays. Only a line the
 * conversion made a different length (or whose words had drifted from its text) loses them.
 */
export const mapText = (rows: Row[], fn: (text: string) => string): Row[] =>
  rows.map((r) => {
    const text = fn(r.text);
    if (text === r.text) return r;
    const chars = [...text];
    const words = r.words;
    if (words?.length && words.map((w) => w.text).join('') === r.text && chars.length === [...r.text].length) {
      let at = 0;
      return { ...r, text, words: words.map((w) => {
        const length = [...w.text].length;
        const piece = chars.slice(at, at + length).join('');
        at += length;
        return { ...w, text: piece };
      }) };
    }
    return { ...forgetAlignment(r), text };
  });

/** Same lines, same times: used to tell whether anything was changed. */
export const sameRows = (a: Row[], b: Row[]): boolean =>
  a.length === b.length && a.every((r, i) => r.time === b[i].time && r.text === b[i].text);

/** What alignment each row carries, as one string: edits that change only this still make the lyrics unsaved. */
export const alignmentSignature = (rows: Row[]): string =>
  JSON.stringify(rows.filter((r) => r.words || r.guess || r.singer || r.end != null || r.role === 'background').map((r) => [r.time, !!r.guess, r.words ?? null, r.singer ?? null, r.end ?? null, r.role ?? 'lead']));
