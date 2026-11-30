"""Ephemeral worker telemetry. Publishing never blocks a task or queries D1."""
import ast
import json
import re
import threading
import time
import uuid

import redis
from celery.signals import worker_ready, worker_shutdown, task_received, task_prerun, task_postrun, task_revoked

from config import REDIS_HOST, REDIS_PORT

PREFIX = "admin:worker:"
HEARTBEAT_SECONDS = 5
HEARTBEAT_TTL = 20
broker = redis.Redis(host=REDIS_HOST, port=REDIS_PORT, db=1,
                     socket_connect_timeout=1, socket_timeout=1)
_lock = threading.Lock()
_stop = threading.Event()
_changed = threading.Event()
_thread = None
_name = None
_key = None
_active = {}
_reserved = {}
CANCEL_PREFIX = "admin:cancel:"
CANCEL_TTL = 3600


class TaskCancelled(Exception):
    """An admin asked for this task to stop; raised at the next checkpoint in the pipeline."""


def request_cancel(task_id: str) -> None:
    broker.set(CANCEL_PREFIX + task_id, 1, ex=CANCEL_TTL)


def clear_cancel(task_id: str | None) -> None:
    if task_id:
        try:
            broker.delete(CANCEL_PREFIX + task_id)
        except redis.RedisError:
            pass


def cancel_requested(task_id: str | None) -> bool:
    """Keyed by task id, so a stale flag never touches a later run of the same song. A Redis outage means "no"."""
    if not task_id:
        return False
    try:
        return bool(broker.exists(CANCEL_PREFIX + task_id))
    except redis.RedisError:
        return False


def check_cancelled(task_id: str | None) -> None:
    if cancel_requested(task_id):
        raise TaskCancelled("Cancelled by an admin")


def describe(args) -> dict:
    """The song a process_request task is about: title and artists, for the admin page."""
    first = args[0] if isinstance(args, (list, tuple)) and args else None
    if isinstance(first, str):  # extract_melody, retry_lyrics, ...: the first argument is the song's id
        return {"track_id": first}
    if not isinstance(first, dict) or not first.get("name"):
        return {}
    return {"title": first["name"], "track_id": first.get("id"),
            "artists": [a.get("name") for a in first.get("artists") or [] if a.get("name")]}


def describe_repr(argsrepr) -> dict:
    """The same from a queued message, which only carries Celery's (possibly truncated) repr of the arguments."""
    if not isinstance(argsrepr, str):
        return {}
    try:
        return describe(ast.literal_eval(argsrepr))
    except (ValueError, SyntaxError, MemoryError):
        match = re.search(r"'name': '((?:[^'\\]|\\.)*)'", argsrepr)
        return {"title": match.group(1)} if match else {}


def report(task_id: str | None, stages: dict, value=None, total=None, times: dict | None = None) -> None:
    """Where a running song is: each stage's state, and how far the vocal separation has got."""
    if not task_id:
        return
    with _lock:
        entry = _active.get(task_id)
        if entry is None:
            return
        changed = entry.get("stages") != stages
        entry["stages"] = dict(stages)
        if times is not None:
            entry["times"] = times
        if total:
            entry["progress"] = min(1.0, max(0.0, value / total))
    if changed:
        _changed.set()  # the progress of a running stage rides the next heartbeat


def publish():
    with _lock:
        if not _name:
            return
        payload = json.dumps({"worker": _name, "active": list(_active.values()),
                              "reserved": list(_reserved.values())})
        key = _key
    broker.set(key, payload, ex=HEARTBEAT_TTL)


@worker_ready.connect
def start(sender=None, **_):
    global _thread, _name, _key
    if _thread and _thread.is_alive():
        return
    with _lock:
        _name = sender.hostname
        _key = PREFIX + uuid.uuid4().hex
        _active.clear()
        _reserved.clear()
    _stop.clear()
    _changed.clear()

    def heartbeat():
        while not _stop.is_set():
            _changed.clear()
            try:
                publish()
            except redis.RedisError:
                pass  # TTL marks us offline; monitoring must not interrupt processing.
            _changed.wait(HEARTBEAT_SECONDS)
        try:
            broker.delete(_key)
        except redis.RedisError:
            pass

    _thread = threading.Thread(target=heartbeat, name="worker-status", daemon=True)
    _thread.start()


@worker_shutdown.connect
def stop(**_):
    _stop.set()
    _changed.set()
    if _thread:
        _thread.join(timeout=2)


@task_received.connect
def received(request=None, **_):
    with _lock:
        _reserved[request.id] = {"id": request.id, "name": request.name, "args": repr(request.args),
                                 **describe(request.args)}
    _changed.set()


@task_prerun.connect
def running(task_id=None, task=None, args=None, **_):
    with _lock:
        _reserved.pop(task_id, None)
        _active[task_id] = {"id": task_id, "name": task.name, "args": repr(args), "started": time.time(),
                            **describe(args)}
    _changed.set()


@task_postrun.connect
def finished(task_id=None, **_):
    with _lock:
        _active.pop(task_id, None)
        _reserved.pop(task_id, None)
    _changed.set()


@task_revoked.connect
def revoked(request=None, **_):
    finished(task_id=request.id)


def snapshot(queue="celery", peek=20):
    """Read only Redis snapshots and queue metadata, never live worker RPCs."""
    keys = list(broker.scan_iter(match=PREFIX + "*", count=100))
    pipe = broker.pipeline(transaction=False)
    for key in keys:
        pipe.get(key)
    pipe.lrange(queue, 0, peek - 1)
    pipe.llen(queue)
    values = pipe.execute()
    workers, active, reserved = set(), [], []
    for raw in values[:-2]:
        if raw is None:  # heartbeat expired between SCAN and GET
            continue
        try:
            data = json.loads(raw)
            name = data["worker"]
            workers.add(name)
            active.extend(t | {"worker": name} for t in data["active"])
            reserved.extend(t | {"worker": name} for t in data["reserved"])
        except (ValueError, KeyError, TypeError):
            continue
    queued = []
    for raw in values[-2]:
        try:
            headers = json.loads(raw).get("headers", {})
            queued.append({"id": headers.get("id"), "name": headers.get("task"), "args": headers.get("argsrepr"),
                           **describe_repr(headers.get("argsrepr"))})
        except (ValueError, AttributeError):
            continue
    # One message can arrive twice (a song promoted to the urgent queue is sent again under the same id), and the
    # copy a busy worker holds is not a second song: list each task once, where it is furthest along.
    seen = {t.get("id") for t in active}
    reserved = _once(reserved, seen)
    queued = _once(queued, seen)
    # `now` is the server's clock: the page measures elapsed time against it, whatever its own clock says
    return {"online": bool(workers), "workers": sorted(workers), "active": active, "now": time.time(),
            "reserved": reserved, "waiting": values[-1], "queued": queued}


def _once(tasks, seen: set):
    kept = []
    for task in tasks:
        if task.get("id") is not None:
            if task["id"] in seen:
                continue
            seen.add(task["id"])
        kept.append(task)
    return kept


def processing_ids() -> set[str]:
    """Songs a worker is running or holds a process_request for: they are not finished, whatever the catalog lists."""
    snap = snapshot()
    return {t["track_id"] for t in snap["active"] + snap["reserved"] + snap["queued"]
            if t.get("name") == "process_request" and t.get("track_id")}


PARTIAL_PREFIX = "lyrics:partial:"
PARTIAL_TTL = 900


def publish_partial(task_id: str | None, rows: list) -> None:
    """What a long search has found so far, for the page that is polling for it. Never lets a task fail."""
    if not task_id:
        return
    try:
        broker.set(PARTIAL_PREFIX + task_id, json.dumps(rows, ensure_ascii=False), ex=PARTIAL_TTL)
    except (redis.RedisError, TypeError, ValueError):
        pass


def read_partial(task_id: str) -> list | None:
    try:
        raw = broker.get(PARTIAL_PREFIX + task_id)
        return json.loads(raw) if raw else None
    except (redis.RedisError, ValueError):
        return None
