"""Played songs are dropped from the front of a queue in batches, keeping the current song the current one."""
import json

from interfaces.queue import RedisQueueInterface, PLAYED_KEEP, PLAYED_TRIM_BATCH
from models.track import Track
from redis_keys import RedisKeys


class FakePipe:
    def __init__(self, store):
        self.store, self.ops, self.queuing = store, [], False

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def watch(self, *keys):
        pass

    def multi(self):
        self.queuing = True

    def get(self, key):
        return self.store.get(key)

    def llen(self, key):
        return len(self.store.get(key, []))

    def ltrim(self, key, start, stop):
        self.ops.append(lambda: self.store.__setitem__(key, self.store[key][start:]))

    def set(self, key, value):
        self.ops.append(lambda: self.store.__setitem__(key, str(value)))

    def execute(self):
        for op in self.ops:
            op()


class FakeRedis:
    def __init__(self, store):
        self.store = store

    def pipeline(self):
        return FakePipe(self.store)


def setup(total, idx):
    room = "r"
    store = {
        RedisKeys.room_queue(room): [json.dumps(Track(id=f"s{i}", name=str(i), artists=[]).model_dump()) for i in range(total)],
        RedisKeys.room_queue_idx(room): str(idx),
    }
    return room, store, RedisQueueInterface(FakeRedis(store))


def test_nothing_is_dropped_until_a_batch_has_piled_up():
    room, store, queue = setup(100, PLAYED_KEEP + PLAYED_TRIM_BATCH - 1)
    assert queue.trim_played(room) == 0
    assert len(store[RedisKeys.room_queue(room)]) == 100


def test_the_oldest_played_songs_go_and_the_current_song_stays_current():
    idx = PLAYED_KEEP + PLAYED_TRIM_BATCH + 5
    room, store, queue = setup(100, idx)
    current = store[RedisKeys.room_queue(room)][idx]
    dropped = queue.trim_played(room)
    assert dropped == idx - PLAYED_KEEP
    kept = store[RedisKeys.room_queue(room)]
    assert int(store[RedisKeys.room_queue_idx(room)]) == PLAYED_KEEP
    assert kept[PLAYED_KEEP] == current
    assert len(kept) == 100 - dropped


def test_an_index_past_the_end_is_left_alone():
    room, store, queue = setup(10, 99)
    assert queue.trim_played(room) == 0
