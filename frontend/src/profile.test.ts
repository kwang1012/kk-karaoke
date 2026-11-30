import assert from 'node:assert/strict';
import test from 'node:test';
import { MAX_ROOM_PROFILES, hasRoomProfile, mergeRoomProfiles, profileIn, readRoomProfiles, sameRoomProfiles, withRoomProfile } from './profile.ts';

const me = { nickname: 'Kai', avatar: 'a.png' };

test('without a profile of its own a room shows the main profile', () => {
  assert.deepEqual(profileIn(me, {}, 'party'), me);
  assert.deepEqual(profileIn(me, { other: { nickname: 'X' } }, 'party'), me);
  assert.deepEqual(profileIn(me, { party: { nickname: 'DJ K' } }, undefined), me);
});

test('a room can change only the name, or only the face', () => {
  assert.deepEqual(profileIn(me, { party: { nickname: 'DJ K' } }, 'party'), { nickname: 'DJ K', avatar: 'a.png' });
  assert.deepEqual(profileIn(me, { party: { avatar: 'b.png' } }, 'party'), { nickname: 'Kai', avatar: 'b.png' });
});

test('a blank name in a room falls back to the main one', () => {
  assert.equal(profileIn(me, { party: { nickname: '  ' } }, 'party').nickname, 'Kai');
});

test('setting a room profile leaves the other rooms alone', () => {
  const next = withRoomProfile({ a: { nickname: 'A' } }, 'b', { nickname: ' B ', avatar: 'b.png' });
  assert.deepEqual(next, { a: { nickname: 'A' }, b: { nickname: 'B', avatar: 'b.png' } });
  assert.ok(hasRoomProfile(next, 'b'));
  assert.ok(!hasRoomProfile(next, 'c'));
});

test('an empty or null profile removes the room override', () => {
  const start = { a: { nickname: 'A' }, b: { nickname: 'B' } };
  assert.deepEqual(withRoomProfile(start, 'a', null), { b: { nickname: 'B' } });
  assert.deepEqual(withRoomProfile(start, 'a', { nickname: '', avatar: ' ' }), { b: { nickname: 'B' } });
});

test('the shared default room and a missing room never keep a profile', () => {
  assert.deepEqual(withRoomProfile({}, 'default', { nickname: 'X' }), {});
  assert.deepEqual(withRoomProfile({}, undefined, { nickname: 'X' }), {});
});

test('the oldest rooms are forgotten past the limit', () => {
  let all = {};
  for (let i = 0; i < MAX_ROOM_PROFILES + 5; i++) all = withRoomProfile(all, `r${i}`, { nickname: `n${i}` });
  assert.equal(Object.keys(all).length, MAX_ROOM_PROFILES);
  assert.ok(!hasRoomProfile(all, 'r0'));
  assert.ok(hasRoomProfile(all, `r${MAX_ROOM_PROFILES + 4}`));
});

test('updating a room moves it to the newest', () => {
  let all = withRoomProfile({}, 'a', { nickname: 'A' });
  all = withRoomProfile(all, 'b', { nickname: 'B' });
  all = withRoomProfile(all, 'a', { nickname: 'A2' });
  assert.deepEqual(Object.keys(all), ['b', 'a']);
});

test('profiles read from an account keep only text, and unknown shapes give nothing', () => {
  assert.deepEqual(readRoomProfiles({ a: { nickname: 'A', avatar: 5 }, b: 'x', c: null, d: { nickname: '' } }), { a: { nickname: 'A' } });
  assert.deepEqual(readRoomProfiles(undefined), {});
  assert.deepEqual(readRoomProfiles([1, 2]), {});
});

test('signing in keeps the account\'s profile for a room and adds the rooms only this device had', () => {
  const merged = mergeRoomProfiles({ party: { nickname: 'DJ K' } }, { party: { nickname: 'old' }, work: { nickname: 'Kai W' } });
  assert.deepEqual(merged, { party: { nickname: 'DJ K' }, work: { nickname: 'Kai W' } });
});

test('room profiles compare by content, not order', () => {
  assert.ok(sameRoomProfiles({ a: { nickname: 'A' }, b: { avatar: 'x' } }, { b: { avatar: 'x' }, a: { nickname: 'A' } }));
  assert.ok(!sameRoomProfiles({ a: { nickname: 'A' } }, { a: { nickname: 'B' } }));
});
