/**
 * Who you are to other people: a name and a face.
 *
 * Everyone has one profile: an account's (the same on every device you sign in on) or, signed out, this device's.
 * In a room you may use a different one, kept for that room only ("Kai" everywhere, "DJ K" at the party).
 * Nothing here knows about React or the network.
 */
export interface Profile {
  nickname?: string;
  avatar?: string;
}

/** Profiles chosen for one room only, by room id. */
export type RoomProfiles = Record<string, Profile>;

/** Rooms remembered. Older ones are forgotten so the list stays small. */
export const MAX_ROOM_PROFILES = 30;

const clean = (value?: string) => value?.trim() || undefined;

/** The profile to show in `roomId`: the room's own name and face where it has them, else the main profile's. */
export function profileIn(base: Profile, overrides: RoomProfiles, roomId?: string): Profile {
  const own = roomId ? overrides[roomId] : undefined;
  return { nickname: clean(own?.nickname) ?? base.nickname, avatar: clean(own?.avatar) ?? base.avatar };
}

/** Whether `roomId` has a profile of its own. */
export const hasRoomProfile = (overrides: RoomProfiles, roomId?: string) => !!roomId && !!overrides[roomId];

/**
 * `overrides` with `roomId`'s own profile set, or removed when `profile` is null or empty.
 * The shared "default" room has no people to tell apart, so it never keeps one.
 */
export function withRoomProfile(overrides: RoomProfiles, roomId: string | undefined, profile: Profile | null): RoomProfiles {
  if (!roomId || roomId === 'default') return overrides;
  const { [roomId]: _old, ...rest } = overrides;
  const nickname = clean(profile?.nickname);
  const avatar = clean(profile?.avatar);
  if (!nickname && !avatar) return rest;
  // the newest is last, so the oldest are the ones dropped
  const kept = Object.entries(rest).slice(-(MAX_ROOM_PROFILES - 1));
  return { ...Object.fromEntries(kept), [roomId]: { ...(nickname ? { nickname } : {}), ...(avatar ? { avatar } : {}) } };
}

/** Room profiles read from untrusted storage (an account's saved data): only names and faces that are text survive. */
export function readRoomProfiles(value: unknown): RoomProfiles {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return {};
  let all: RoomProfiles = {};
  for (const [roomId, entry] of Object.entries(value as Record<string, unknown>)) {
    if (!entry || typeof entry !== 'object') continue;
    const { nickname, avatar } = entry as Record<string, unknown>;
    all = withRoomProfile(all, roomId, {
      nickname: typeof nickname === 'string' ? nickname : undefined,
      avatar: typeof avatar === 'string' ? avatar : undefined,
    });
  }
  return all;
}

/** On signing in: what this device kept for rooms the account has nothing for joins the account's; the account wins on a clash. */
export function mergeRoomProfiles(account: RoomProfiles, device: RoomProfiles): RoomProfiles {
  let merged = account;
  for (const [roomId, profile] of Object.entries(device)) {
    if (!(roomId in account)) merged = withRoomProfile(merged, roomId, profile);
  }
  return merged;
}

/** Whether two sets of room profiles say the same thing. */
export const sameRoomProfiles = (a: RoomProfiles, b: RoomProfiles) => JSON.stringify(sortedKeys(a)) === JSON.stringify(sortedKeys(b));
const sortedKeys = (all: RoomProfiles) => Object.keys(all).sort().map((id) => [id, all[id].nickname ?? '', all[id].avatar ?? '']);
