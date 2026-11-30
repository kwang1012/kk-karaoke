import assert from 'node:assert/strict';
import { test } from 'node:test';
import { newRow, type Row } from './model.ts';
import { DEFAULT_FIND, compile, findMatches, groupByRow, matchAtOrAfter, matchBefore, replaceAll, replaceInRow, replaceOne } from './search.ts';

const rows = (...texts: string[]): Row[] => texts.map((t, i) => newRow(t, i));
const withWords = (parts: string[]): Row => ({
  ...newRow(parts.join(''), 10),
  words: parts.map((text, k) => ({ start: 10 + k, end: 10.9 + k, text })),
});
const find = (r: Row[], q: string, o = {}) => findMatches(r, q, { ...DEFAULT_FIND, ...o });

test('finds every match, ignoring case unless asked', () => {
  const r = rows('Hello hello', 'say HELLO', 'nothing');
  assert.deepEqual(find(r, 'hello').map((m) => [m.row, m.start]), [[0, 0], [0, 6], [1, 4]]);
  assert.equal(find(r, 'hello', { caseSensitive: true }).length, 1);
});

test('text that looks like a pattern is plain text unless regex is on', () => {
  const r = rows('a.b (c) a-b');
  assert.equal(find(r, '.').length, 1);
  assert.equal(find(r, '(c)').length, 1);
  assert.equal(find(r, 'a.b', { regex: true }).length, 2);
});

test('whole word does not match inside a longer word', () => {
  const r = rows('cat concat cat.');
  assert.equal(find(r, 'cat', { wholeWord: true }).length, 2);
  assert.equal(find(r, 'cat').length, 3);
});

test('a bad pattern finds nothing and says why; an empty one is not a search', () => {
  assert.equal(find(rows('a(b'), '(', { regex: true }).length, 0);
  assert.ok('error' in (compile('(', { ...DEFAULT_FIND, regex: true }) as object));
  assert.equal(compile('', DEFAULT_FIND), null);
});

test('a pattern that matches nothing is skipped instead of looping', () => {
  assert.equal(find(rows('abc'), 'x*', { regex: true }).length, 0);
});

test('Chinese text is found by its characters', () => {
  assert.equal(find(rows('我不難過', '難過了'), '難過').length, 2);
});

test('a regex replacement can use capture groups', () => {
  const r = rows('John Smith');
  const [m] = find(r, '(\\w+) (\\w+)', { regex: true });
  assert.equal(replaceOne(r, m, '$2, $1', { ...DEFAULT_FIND, regex: true })[0].text, 'Smith, John');
  assert.equal(replaceOne(r, m, '$$1', { ...DEFAULT_FIND, regex: true })[0].text, '$1');
});

test('a plain replacement is taken literally, dollar signs and all', () => {
  const r = rows('cost');
  assert.equal(replaceOne(r, find(r, 'cost')[0], '$1', DEFAULT_FIND)[0].text, '$1');
});

test('replacing inside one word keeps that word and every other word timed', () => {
  const row = withWords(['I ', 'love ', 'you']);
  const [m] = find([row], 'lov');
  const out = replaceInRow(row, m.start, m.end, 'LOV');
  assert.equal(out.text, 'I LOVe you');
  assert.deepEqual(out.words, [row.words![0], { ...row.words![1], text: 'LOVe ' }, row.words![2]]);
});

test('a match across words joins them into one word spanning their time', () => {
  const row = withWords(['I ', 'love ', 'you']);
  const [m] = find([row], 'love you');
  const out = replaceInRow(row, m.start, m.end, 'miss u');
  assert.equal(out.text, 'I miss u');
  assert.deepEqual(out.words, [row.words![0], { start: 11, end: 12.9, text: 'miss u' }]);
});

test('deleting a whole word removes it and keeps the rest timed', () => {
  const row = withWords(['a ', 'big ', 'dog']);
  const [m] = find([row], 'big ');
  const out = replaceInRow(row, m.start, m.end, '');
  assert.equal(out.text, 'a dog');
  assert.deepEqual(out.words, [row.words![0], row.words![2]]);
});

test('deleting every word leaves a line with no timing for words', () => {
  const row = withWords(['hi']);
  const out = replaceInRow(row, 0, 2, '');
  assert.equal(out.text, '');
  assert.equal(out.words, undefined);
});

test('words that drifted from the text are dropped rather than guessed at', () => {
  const row: Row = { ...newRow('hello world', 1), words: [{ start: 1, end: 2, text: 'hello' }] };
  const out = replaceInRow(row, 0, 5, 'bye');
  assert.equal(out.text, 'bye world');
  assert.equal(out.words, undefined);
});

test('replace all handles several matches in a line and keeps the timing', () => {
  const row = withWords(['la ', 'la ', 'land']);
  const matches = find([row], 'la');
  const out = replaceAll([row], matches, 'na', DEFAULT_FIND);
  assert.equal(out[0].text, 'na na nand');
  assert.deepEqual(out[0].words!.map((w) => w.start), [10, 11, 12]);
});

test('replacing with nothing changed returns the same rows', () => {
  const r = rows('same');
  assert.equal(replaceOne(r, find(r, 'same')[0], 'same', DEFAULT_FIND), r);
});

test('next and previous wrap around', () => {
  const m = find(rows('a', 'a', 'a'), 'a');
  assert.equal(matchAtOrAfter(m, 1, 1), 2);
  assert.equal(matchAtOrAfter(m, 2, 1), 0);
  assert.equal(matchBefore(m, 1, 0), 0);
  assert.equal(matchBefore(m, 0, 0), 2);
  assert.equal(matchAtOrAfter([], 0, 0), -1);
});

test('matches are grouped by line with the current one marked', () => {
  const m = find(rows('aa', 'b', 'a'), 'a');
  const g = groupByRow(m, 1);
  assert.deepEqual(g.get(0), { ranges: [{ start: 0, end: 1 }, { start: 1, end: 2 }], current: 1 });
  assert.equal(g.get(1), undefined);
  assert.equal(g.get(2)!.current, -1);
});
