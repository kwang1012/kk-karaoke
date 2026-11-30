import { useMemo } from 'react';
import { User } from 'src/models/user';
import { api } from 'src/utils/api';
import { profileOf, saveProfile, useAuthStore } from 'src/lib/auth';
import { PRESET_AVATARS, uuid } from 'src/utils';
import { roomForAccount } from 'src/accountRoom';
import { carryQueue } from 'src/carryQueue';
import { create } from 'zustand';
import { persist, createJSONStorage } from 'zustand/middleware';
import { usePlayerTabStore } from './playerTab';
import { getDeviceId } from 'src/deviceId';
import { isActiveDevice } from 'src/activePlayer';
import { Profile, RoomProfiles, hasRoomProfile, mergeRoomProfiles, profileIn, sameRoomProfiles, withRoomProfile } from 'src/profile';

export interface RoomState {
  roomId?: string; // The ID of the room
  joinedRoom?: string;
  code?: string; // The short code others can type to join the room
  setCode: (code?: string) => void;
  // The main profile: the account's (shared by all your devices) or, signed out, this device's.
  avatar?: string;
  setAvatar: (avatar: string) => void;
  nickname?: string;
  setNickname: (nickname: string) => void;
  // Name and face used in one room only, by room id. Rooms without an entry use the main profile.
  roomProfiles: RoomProfiles;
  setRoomProfile: (roomId: string | undefined, profile: Profile | null) => void;
  participants: User[]; // The participants in the room
  currentTime: number; // The current time of the room
  isOn: boolean; // Whether the user is online
  playing: boolean; // Whether the user is playing
  volume: number; // The volume of the room
  leaveRoom: () => void; // Leave the room
  setJoinedRoom: (roomId?: string) => void; // Set the ID of the room
  setRoomId: (roomId: string) => void; // Set the ID of the room
  addParticipant: (person: User) => void; // Add a participant to the room
  removeParticipant: (person: User) => void; // Remove a participant from the room
  fetchRoom: (roomId: string) => Promise<any>; // Fetch the room ID from the server
}

export const useRoomStore = create<RoomState>()(
  persist(
    (set, get) => ({
      participants: [],
      roomProfiles: {},
      setRoomProfile: (roomId, profile) =>
        set((state) => ({ roomProfiles: withRoomProfile(state.roomProfiles, roomId, profile) })),
      setCode: (code?: string) => set({ code }),
      currentTime: 0,
      isOn: false,
      playing: false,
      volume: 0.8,
      setRoomId: (roomId: string) =>
        set(() => ({
          roomId,
          currentTime: 0,
          isOn: false,
          playing: false,
        })),
      setAvatar: (avatar: string) =>
        set(() => ({
          avatar,
        })),
      setNickname: (nickname: string) =>
        set(() => ({
          nickname,
        })),
      setJoinedRoom: (roomId?: string) =>
        set(() => ({
          joinedRoom: roomId,
        })),
      addParticipant: (person: User) => {
        const existing = get().participants;
        // someone who changed their name or face in this room is told again: show the new one
        const exists = existing.some((item) => item.id === person.id);
        set({ participants: exists ? existing.map((item) => (item.id === person.id ? person : item)) : [...existing, person] });
      },
      removeParticipant: (person: User) => {
        set((state) => ({
          participants: state.participants.filter((p) => p.id !== person.id),
        }));
      },
      leaveRoom: () => {
        set(() => ({
          joinedRoom: undefined,
        }));
      },
      //
      fetchRoom: async (activeRoomId: string) => {
        try {
          const { data } = await api.get(`/room/${activeRoomId}`);
          set({
            participants: data.participants,
            currentTime: data.currentTime,
            isOn: data.isOn,
            playing: data.playing,
            volume: data.volume,
            code: data.code ?? undefined,
          });
          return data;
        } catch (error) {
          console.error('Error fetching room participants:', error);
          set(() => ({
            participants: [],
          }));
        }
      },
    }),
    {
      name: 'room-storage', // unique name
      storage: createJSONStorage(() => localStorage),
      partialize: (state) => ({
        roomId: state.roomId,
        joinedRoom: state.joinedRoom,
        avatar: state.avatar,
        nickname: state.nickname,
        roomProfiles: state.roomProfiles,
      }),
    }
  )
);

export const useJam = () => {
  const roomId = useRoomStore((state) => state.roomId);
  const joinedRoom = useRoomStore((state) => state.joinedRoom);
  const participants = useRoomStore((state) => state.participants);
  const isInJam = useMemo(() => {
    if (roomId === 'default') return false;
    if (joinedRoom === undefined) return false;
    if (joinedRoom === '') return false;
    return roomId !== joinedRoom;
  }, [roomId, joinedRoom]);
  const isPlayerTab = usePlayerTabStore((state) => state.isPlayerTab);
  // Owner: this is your own room, not someone else's jam (you are a singer there).
  // Player: of the owner's devices and tabs, the one that plays the audio and reports the position;
  // the others behave like remotes. A singer in a jam is never the player.
  const isOwner = !isInJam;
  // ...and across the account's devices, the one the server named
  const activeDevice = usePlayerTabStore((state) => state.activeDevice);
  const isPlayerDevice = isActiveDevice(activeDevice, getDeviceId(), roomId);
  const isPlayer = isOwner && isPlayerTab && isPlayerDevice;
  return {
    isInJam,
    isOwner,
    isPlayer,
    isPlayerDevice,
    participants,
  };
};

export const useActiveRoomId = () => {
  const roomId = useRoomStore((state) => state.roomId);
  const joinedRoomId = useRoomStore((state) => state.joinedRoom);
  return joinedRoomId || roomId || 'default'; // default should not happen
};

/** Whether this device has a name and face to join with (not whether anyone is signed in). */
export const useHasProfile = () =>
  useRoomStore((state) => !!(state.roomId && state.nickname && state.avatar));

/** The name and face to show in the room this device is in now: the room's own if it has one, else the main profile. */
export function currentProfile(state: RoomState = useRoomStore.getState()): Profile {
  return profileIn({ nickname: state.nickname, avatar: state.avatar }, state.roomProfiles, state.joinedRoom || state.roomId);
}

/** Like currentProfile, and follows changes. */
export const useRoomProfile = (): Profile => {
  const nickname = useRoomStore((state) => state.nickname);
  const avatar = useRoomStore((state) => state.avatar);
  const roomProfiles = useRoomStore((state) => state.roomProfiles);
  const roomId = useRoomStore((state) => state.joinedRoom || state.roomId);
  return useMemo(() => profileIn({ nickname, avatar }, roomProfiles, roomId), [nickname, avatar, roomProfiles, roomId]);
};

/** Whether the room this device is in now has a name and face of its own. */
export const useHasRoomProfile = () =>
  useRoomStore((state) => hasRoomProfile(state.roomProfiles, state.joinedRoom || state.roomId));

/** Signing in takes the account's name and face (or gives it this device's), so no device asks again. Room profiles are shared the same way. */
function adoptProfile(session: NonNullable<ReturnType<typeof useAuthStore.getState>['session']>) {
  const saved = profileOf(session);
  const local = useRoomStore.getState();
  const accountHasProfile = !!(session.user.user_metadata?.nickname && saved.avatar);
  const nickname = accountHasProfile ? saved.nickname! : local.nickname || saved.nickname || 'Guest';
  const avatar = accountHasProfile ? saved.avatar! : local.avatar || PRESET_AVATARS[0];
  const roomProfiles = mergeRoomProfiles(saved.roomProfiles, local.roomProfiles);
  useRoomStore.setState({ nickname, avatar, roomProfiles });
  if (!accountHasProfile || !sameRoomProfiles(roomProfiles, saved.roomProfiles)) saveProfile(nickname, avatar, roomProfiles).catch(() => {});
}

// While signed in, a changed name or face (main or for one room) follows the account to the other devices.
useRoomStore.subscribe((state, previous) => {
  const session = useAuthStore.getState().session;
  if (!session || !state.nickname || !state.avatar) return;
  if (state.nickname === previous.nickname && state.avatar === previous.avatar && state.roomProfiles === previous.roomProfiles) return;
  const saved = profileOf(session);
  if (saved.nickname === state.nickname && saved.avatar === state.avatar && sameRoomProfiles(saved.roomProfiles, state.roomProfiles)) return;
  saveProfile(state.nickname, state.avatar, state.roomProfiles).catch(() => {});
});

/** Another device changed the account's profile: this one shows it too (the account is the truth, so removals arrive as well). */
function followAccountProfile(session: NonNullable<ReturnType<typeof useAuthStore.getState>['session']>) {
  const saved = profileOf(session);
  const local = useRoomStore.getState();
  if (!saved.nickname || !saved.avatar) return;
  if (saved.nickname === local.nickname && saved.avatar === local.avatar && sameRoomProfiles(saved.roomProfiles, local.roomProfiles)) return;
  useRoomStore.setState({ nickname: saved.nickname, avatar: saved.avatar, roomProfiles: saved.roomProfiles });
}

// Follow the signed-in account: its id is the room, on every device.
useAuthStore.subscribe((state, previous) => {
  const userId = state.session?.user.id;
  const previousUserId = previous.session?.user.id;
  if (userId === previousUserId) {
    // a refreshed token is the same account, but it may carry a profile another device changed
    const profile = (session: typeof state.session) => JSON.stringify(profileOf(session));
    if (state.session && profile(state.session) !== profile(previous.session)) followAccountProfile(state.session);
    return;
  }
  if (userId) adoptProfile(state.session!);
  const change = roomForAccount(useRoomStore.getState(), userId, previousUserId, uuid);
  if (!change) return;
  const { migrateFrom, ...rooms } = change;
  useRoomStore.setState({ ...rooms, currentTime: 0, isOn: false, playing: false, code: undefined });
  if (!migrateFrom) return;
  // The server moves the old room if this account opened it as a jam (the queue then arrives over the websocket);
  // otherwise this device re-adds its own songs. Either way the account room is never added to once it has songs.
  api
    .post('room/migrate', { source: migrateFrom })
    .catch(() => {})
    .then(() =>
      carryQueue(migrateFrom, userId!, {
        queue: (room) => api.get(`queue/${room}/tracks`).then(({ data }) => data),
        add: (room, track) => api.post(`queue/${room}/add`, track),
        setIndex: (room, index) => api.post(`queue/${room}/update_queue_idx`, { index }),
      })
    )
    .catch((error) => console.error('Could not carry the queue over:', error));
});
