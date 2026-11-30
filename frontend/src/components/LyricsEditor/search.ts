/**
 * Find and replace over the lines' text. Pure functions on rows, like model.ts.
 *
 * A match is a stretch of one line's text. Replacing keeps the timing of every word the match did not
 * touch; the words it did touch become one word that spans their time.
 */
import type { AlignedWord, Row } from './model';

export type FindOptions = { caseSensitive: boolean; wholeWord: boolean; regex: boolean };

export const DEFAULT_FIND: FindOptions = { caseSensitive: false, wholeWord: false, regex: false };

export type Match = {
  row: number;
  /** Offsets into the row's text. */
  start: number;
  end: number;
  /** The whole match, then its capture groups (for `$1` in a regex replacement). */
  groups: (string | undefined)[];
  named: Record<string, string | undefined>;
};

const WORD_CHAR = '[\\p{L}\\p{N}_]';

/** The pattern for a query, or why it is not one. Null when there is nothing to look for. */
export function compile(query: string, options: FindOptions): { re: RegExp } | { error: string } | null {
  if (!query) return null;
  let source = options.regex ? query : query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  if (options.wholeWord) source = `(?<!${WORD_CHAR})(?:${source})(?!${WORD_CHAR})`;
  try {
    return { re: new RegExp(source, `gu${options.caseSensitive ? '' : 'i'}`) };
  } catch (e) {
    return { error: e instanceof Error ? e.message.replace(/^Invalid regular expression: /, '') : 'Invalid pattern' };
  }
}

/** Every match in reading order. A pattern that can match nothing (an empty match) is skipped. */
export function findMatches(rows: Row[], query: string, options: FindOptions): Match[] {
  const compiled = compile(query, options);
  if (!compiled || 'error' in compiled) return [];
  const out: Match[] = [];
  rows.forEach((row, i) => {
    for (const m of row.text.matchAll(compiled.re)) {
      if (!m[0].length) continue;
      out.push({ row: i, start: m.index!, end: m.index! + m[0].length, groups: [...m], named: { ...m.groups } });
    }
  });
  return out;
}

/** What a match is replaced with: the text as typed, or in a pattern, with `$1`, `$&` and `$<name>` filled in. */
export function replacementFor(match: Match, template: string, options: FindOptions): string {
  if (!options.regex) return template;
  return template.replace(/\$(\$|&|\d{1,2}|<[^>]*>)/g, (all, key: string) => {
    if (key === '$') return '$';
    if (key === '&') return match.groups[0] ?? '';
    if (key[0] === '<') return match.named[key.slice(1, -1)] ?? '';
    const n = Number(key);
    return n > 0 && n < match.groups.length ? match.groups[n] ?? '' : all;
  });
}

/** The row with `[start, end)` of its text replaced, keeping the timing of the words that are left alone. */
export function replaceInRow(row: Row, start: number, end: number, text: string): Row {
  const next = row.text.slice(0, start) + text + row.text.slice(end);
  if (next === row.text) return row;
  const words = row.words;
  if (!words?.length || words.map((w) => w.text).join('') !== row.text) {
    // no word timing to keep (or it has drifted from the text)
    const { words: _words, guess: _guess, end: _end, ...rest } = row;
    return { ...rest, text: next };
  }
  // the words the match touches, and where the first and last of them start in the text
  let from = -1;
  let to = -1;
  let fromAt = 0;
  let toAt = 0;
  let at = 0;
  words.forEach((word, k) => {
    const wordAt = at;
    at += word.text.length;
    if (at <= start || wordAt >= end) return;
    if (from < 0) [from, fromAt] = [k, wordAt];
    [to, toAt] = [k, wordAt];
  });
  if (from < 0) {
    const { words: _words, guess: _guess, end: _end, ...rest } = row; // a bare insertion between words: nothing to keep
    return { ...rest, text: next };
  }
  const first = words[from];
  const last = words[to];
  // joined into one word spanning their time; a word with nothing left of it is gone
  const merged = first.text.slice(0, start - fromAt) + text + last.text.slice(end - toAt);
  const out = [
    ...words.slice(0, from),
    ...(merged ? [{ start: first.start, end: last.end, text: merged }] : []),
    ...words.slice(to + 1),
  ];
  if (out.length === 0) {
    const { words: _words, guess: _guess, end: _end, ...rest } = row;
    return { ...rest, text: next };
  }
  return { ...row, text: next, words: out };
}

/** The rows with one match replaced. */
export function replaceOne(rows: Row[], match: Match, template: string, options: FindOptions): Row[] {
  const row = rows[match.row];
  if (!row) return rows;
  const replaced = replaceInRow(row, match.start, match.end, replacementFor(match, template, options));
  return replaced === row ? rows : rows.map((r, i) => (i === match.row ? replaced : r));
}

/** The rows with every match replaced (later ones first, so the offsets of earlier ones hold). */
export function replaceAll(rows: Row[], matches: Match[], template: string, options: FindOptions): Row[] {
  const byRow = new Map<number, Match[]>();
  for (const m of matches) byRow.set(m.row, [...(byRow.get(m.row) ?? []), m]);
  return rows.map((row, i) => {
    let current = row;
    for (const m of [...(byRow.get(i) ?? [])].reverse()) {
      current = replaceInRow(current, m.start, m.end, replacementFor(m, template, options));
    }
    return current;
  });
}

/** The index of the first match at or after a place in the text, wrapping to the first. -1 when there are none. */
export function matchAtOrAfter(matches: Match[], row: number, offset: number): number {
  if (matches.length === 0) return -1;
  const found = matches.findIndex((m) => m.row > row || (m.row === row && m.start >= offset));
  return found < 0 ? 0 : found;
}

/** The index of the last match before a place in the text, wrapping to the last. -1 when there are none. */
export function matchBefore(matches: Match[], row: number, offset: number): number {
  if (matches.length === 0) return -1;
  for (let i = matches.length - 1; i >= 0; i--) {
    const m = matches[i];
    if (m.row < row || (m.row === row && m.start < offset)) return i;
  }
  return matches.length - 1;
}

export type RowFind = { ranges: { start: number; end: number }[]; current: number };

/** Each row's matches (for highlighting) and which of them is the current one (-1 for none). */
export function groupByRow(matches: Match[], current: number): Map<number, RowFind> {
  const out = new Map<number, RowFind>();
  matches.forEach((m, i) => {
    const entry = out.get(m.row) ?? { ranges: [], current: -1 };
    if (i === current) entry.current = entry.ranges.length;
    entry.ranges.push({ start: m.start, end: m.end });
    out.set(m.row, entry);
  });
  return out;
}
