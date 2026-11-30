import assert from 'node:assert/strict';
import { test } from 'node:test';
import { guideLevelOf, hasFullVocal, toggledGuideLevel } from './vocalMode.ts';

test('the toggle flips between karaoke and the full original vocal', () => {
  assert.equal(toggledGuideLevel(1), 0);
  assert.equal(toggledGuideLevel(0), 1);
  assert.equal(toggledGuideLevel(0.25), 1);
  assert.equal(hasFullVocal(1), true);
  assert.equal(hasFullVocal(0.25), false);
});

test('an owner and a remote applying the same toggle converge on the same level', () => {
  let owner = 1;
  let remote = 1;
  for (let i = 0; i < 4; i++) {
    owner = toggledGuideLevel(owner);
    remote = toggledGuideLevel(remote);
    assert.equal(remote, owner);
    assert.equal(owner, i % 2 ? 1 : 0);
  }
});

test('a message from a client that only knows vocalOn still sets the level', () => {
  assert.equal(guideLevelOf({ vocalOn: true }), 1);
  assert.equal(guideLevelOf({ vocalOn: false }), 0);
  assert.equal(guideLevelOf({ vocalOn: true, guideLevel: 0.3 }), 0.3);
  assert.equal(guideLevelOf({}), undefined);
});
