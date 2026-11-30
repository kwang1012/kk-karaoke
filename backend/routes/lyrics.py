import asyncio
import os
import threading
import time
from typing import Optional, Union
import hashlib
from fastapi import APIRouter, Depends, Request
from pydantic import BaseModel, Field
from auth import require_admin, require_host
from models.track import LyricsDelay
from models.requests import AlignRequest, ReportRequest, UpdateLyricsRequest
from managers import r2
from services import library, lyrics_reports
from services.lyrics_sources import find_lyrics, parse_lrc, details_for_line, format_lrc, normalize_vocal_markers, is_guess, lyrics_summary, read_meta, set_aligned, words_for_line, write_meta
from services.tasks import celery
from managers import catalog
from utils import LYRICS_DIR, get_lyrics_path
import re
from fastapi.responses import JSONResponse, PlainTextResponse
from interfaces.queue import RedisQueueInterface
from managers.db import get_db, get_redis
from managers.websocket import WebSocketManager
import cutlet
from hangul_romanize import Transliter
from hangul_romanize.rule import academic
from lingua import Language, LanguageDetectorBuilder

router = APIRouter()
ws_manager = WebSocketManager()

transliter = Transliter(academic)
katsu = cutlet.Cutlet()
detector = LanguageDetectorBuilder.from_languages(
    *[Language.JAPANESE, Language.KOREAN, Language.ENGLISH, Language.CHINESE]
).build()


class LookupRequest(BaseModel):
    title: str = Field(min_length=1, max_length=200)
    artist: str = Field(default="", max_length=200)
    album: Optional[str] = Field(default=None, max_length=200)
    duration: Optional[float] = Field(default=None, ge=0, le=7200)


_LOOKUP_TTL_S = 6 * 3600
_lookups: dict[tuple, tuple[float, dict]] = {}
_lookups_lock = threading.Lock()


def _lookup_lyrics(body: LookupRequest) -> dict:
    """Timed lyrics for a song by its name, with no recording of ours behind it (a Spotify song that has no karaoke version)."""
    key = (body.title.casefold(), body.artist.casefold(), round(body.duration or 0))
    now = time.monotonic()
    with _lookups_lock:
        hit = _lookups.get(key)
    if hit and now - hit[0] < _LOOKUP_TTL_S:
        return hit[1]
    names = [n.strip() for n in body.artist.split(",") if n.strip()]
    result = find_lyrics(body.title, names, body.album, body.duration, None)
    lines = parse_lrc(result.lrc) if result else []
    answer = {
        "lyrics": [{"time": round(t, 2), "text": text, "romanized": None} for t, text in lines],
        "content": "", "delay": 0, "confidence": result.confidence if result else None, "video_id": None,
    }
    if lines:  # a song with none is asked again next time: a provider may have been down
        with _lookups_lock:
            _lookups[key] = (now, answer)
    return answer


@router.post("/lookup")
async def lookup_lyrics(body: LookupRequest, _host: dict = Depends(require_host)):
    """Lyrics by title and artist, for a song that is played elsewhere: the Mac app shows them while Spotify plays it."""
    answer = await asyncio.to_thread(_lookup_lyrics, body)
    if not answer["lyrics"]:
        return JSONResponse(status_code=404, content={"error": "Lyrics not found"})
    return JSONResponse(content=answer)


@router.post("/delay")
async def update_delay(
    lyrics_delay: LyricsDelay,
    redis_interface: RedisQueueInterface = Depends(
        lambda: RedisQueueInterface(get_db())
    ),
):
    redis_interface.store_track_delay(lyrics_delay.id, lyrics_delay.delay)
    # Everyone sees the same lyric timing: tell connected clients about the new delay.
    await ws_manager.broadcast({
        "type": "lyrics",
        "data": {"action": "delay", "track_id": lyrics_delay.id, "delay": lyrics_delay.delay},
    })
    return {"message": "Delay updated successfully"}


@router.get("/status")
def lyrics_status():
    """What every track's lyrics are, in one call: for a list that wants to show which need attention."""
    out = {}
    for record in catalog.records():
        assets = record["assets"]
        if not any(k in assets and assets[k]["state"] in ("ready", "pending") for k in ("lyrics", "lyrics-meta")):
            continue
        meta = assets.get("lyrics-meta", {}).get("metadata", {})
        out[record["id"]] = {
            "has_lyrics": assets.get("lyrics", {}).get("state") == "ready",
            "has_plain": bool(meta.get("plain")),
            "confidence": meta.get("confidence"),
            "source": meta.get("source"),
            "edited": bool(meta.get("edited")),
        }
    return JSONResponse(content=out)


_TASK_STATES = {"PENDING": "pending", "STARTED": "running", "RETRY": "running",
                "SUCCESS": "done", "FAILURE": "failed"}


def _task_status(task_id: str):
    """Where a worker task stands. `pending` covers both queued and running: the worker reports only the end."""
    job = catalog.job(task_id)
    if job:
        import json
        body = {"state": {"queued": "pending", "running": "running", "retry": "running",
                          "completed": "done", "failed": "failed", "cancelled": "failed"}[job["state"]]}
        if job.get("result") is not None:
            body["result"] = json.loads(job["result"])
        if job.get("error"):
            body["error"] = job["error"]
        return JSONResponse(content=body)
    result = celery.AsyncResult(task_id)  # tasks queued before the catalog migration
    body: dict = {"state": _TASK_STATES.get(result.state, "pending")}
    if result.state == "SUCCESS":
        body["result"] = result.result
    elif result.state == "FAILURE":
        body["error"] = str(result.result)
    return JSONResponse(content=body)


@router.get("/refresh/{task_id}")
def refresh_status(task_id: str):
    return _task_status(task_id)


@router.get("/align/{task_id}")
def align_status(task_id: str):
    """A finished alignment's result is the proposal: `lines` (time, text, anchored, confidence, words) and `score`."""
    return _task_status(task_id)


@router.get("/candidates/{task_id}")
def candidates_status(task_id: str):
    """A finished search's result is the list of candidates, best fit first. While it runs, `partial` holds the
    sheets found so far in the same shape, so the page can show them without waiting for the slower sources."""
    import json
    from services import worker_status

    response = _task_status(task_id)
    body = json.loads(response.body)
    if body.get("state") in ("pending", "running"):
        partial = worker_status.read_partial(task_id)
        if partial is not None:
            body["partial"] = partial
    return JSONResponse(content=body)


@router.get("/{track_id}/info")
def lyrics_info(track_id: str):
    """What a track's lyrics are and where they came from, whether or not it has any."""
    return JSONResponse(content={**lyrics_summary(track_id), "plain": read_meta(track_id).get("plain")})


@router.post("/{track_id}/refresh")
def refresh_lyrics(track_id: str, force: bool = False, _admin: dict = Depends(require_admin)):
    """
    Look for a track's lyrics again, on the worker (a transcript can take a minute). Hand edits are
    not thrown away unless the caller says so.
    """
    if library.load_track(track_id) is None:
        return JSONResponse(status_code=404, content={"error": "Unknown track"})
    if not force and read_meta(track_id).get("edited"):
        return JSONResponse(status_code=409, content={
            "error": "edited", "message": "These lyrics were edited by hand. Refreshing replaces your edits."})
    task = celery.send_task("refresh_lyrics", args=[track_id])
    return JSONResponse(content={"task": task.id})


@router.post("/{track_id}/candidates")
def find_candidates(track_id: str, _admin: dict = Depends(require_admin)):
    """Look for every lyric sheet that could be this track's, on the worker. Nothing is saved or replaced."""
    if library.load_track(track_id) is None:
        return JSONResponse(status_code=404, content={"error": "Unknown track"})
    task = celery.send_task("find_candidates", args=[track_id])
    return JSONResponse(content={"task": task.id})


@router.post("/{track_id}/align")
def align_lyrics(track_id: str, data: AlignRequest, _admin: dict = Depends(require_admin)):
    """
    Propose times for the lines in the request (the editor's, saved or not) from the track's vocals,
    on the worker (the first time it has to listen to the whole song). Nothing saved is touched:
    the caller shows the proposal and sends it back through /update if the user accepts it.
    """
    if library.load_track(track_id) is None:
        return JSONResponse(status_code=404, content={"error": "Unknown track"})
    if not any(line.text.strip() for line in data.lines):
        return JSONResponse(status_code=400, content={"error": "empty", "message": "There are no words to align."})
    task = celery.send_task("align_lyrics", args=[track_id, [[line.time, line.text] for line in data.lines]])
    return JSONResponse(content={"task": task.id})


@router.get("/{track_id}")
def get_lyrics(
    track_id: str,
    redis_interface: RedisQueueInterface = Depends(
        lambda: RedisQueueInterface(get_db())
    ),
):
    file_path = get_lyrics_path(track_id)
    meta = read_meta(track_id)  # one catalog round trip, whichever branch needs it
    if not file_path:
        plain = meta.get("plain")
        if plain:
            # Words without timing: no lines to highlight, so the client shows them as text.
            return JSONResponse(content={
                "lyrics": [], "content": "", "plain": plain, "delay": 0, "confidence": "unsynced",
                "video_id": meta.get("video_id"),
            })
        return JSONResponse(status_code=404, content={"error": "Lyrics not found"})
    try:
        romanized_exists = redis_interface.check_romanized_lyrics(track_id)
        if romanized_exists:
            romanized_lines: list[Union[str, None]] = (
                redis_interface.get_romanized_lyrics(track_id) or []
            )
        else:
            romanized_lines = []
        with open(file_path, "r", encoding="utf-8") as f:
            raw_lines = f.readlines()

        pattern = re.compile(r"\[(\d{2}):(\d{2})\.(\d{2,3})\](.*)")
        lyrics = []
        delay = redis_interface.get_track_delay(track_id)
        # romanized_lines is indexed by parsed lyric line (matches only), so a file
        # with header/blank lines doesn't shift or overflow the index.
        lyric_idx = 0
        for line in raw_lines:
            match = pattern.match(line.strip())
            if match:
                minutes = int(match.group(1))
                seconds = float(match.group(2))
                ms = float("0." + match.group(3))

                timestamp = round(minutes * 60 + seconds + ms, 2)
                text = match.group(4).strip()
                if romanized_exists:
                    romanized = (
                        romanized_lines[lyric_idx]
                        if lyric_idx < len(romanized_lines) else None
                    )
                else:
                    lang = detector.detect_language_of(text)
                    romanized = None
                    if lang == Language.KOREAN:
                        romanized = transliter.translit(text)
                    elif lang == Language.JAPANESE:
                        romanized = katsu.romaji(text)
                    romanized_lines.append(romanized)
                lyric_idx += 1
                lyrics.append({
                    "time": timestamp,
                    "text": text,
                    "romanized": romanized,
                    # Per-word timing when we have a verified one; absent otherwise.
                    "words": words_for_line(meta, timestamp),
                    # Placed by guesswork when the sheet was aligned to the audio.
                    **({"guess": True} if is_guess(meta, timestamp) else {}),
                    **details_for_line(meta, lyric_idx - 1, timestamp, text),
                })
        if not romanized_exists and any(line is not None for line in romanized_lines):
            redis_interface.store_romanized_lyrics(track_id, romanized_lines)

        display = normalize_vocal_markers(lyrics)
        content = "".join(raw_lines)
        if display != lyrics:
            # The editor receives the same rows as playback, so a save retains assignments.
            headers = [line.strip() for line in raw_lines if re.match(r"^\[[A-Za-z]+:", line.strip())]
            content = "\n".join([*headers, format_lrc([(line["time"], line["text"]) for line in display])])
        return JSONResponse(
            # The delay is returned, not baked into the times: clients apply it themselves
            # (so adjusting it live doesn't need a refetch and can't be applied twice).
            content={
                "lyrics": display,
                "content": content,
                "delay": delay or 0,
                # How far to trust the timing; null for lyrics fetched before this was recorded.
                "confidence": meta.get("confidence"),
                # The recording these lyrics were timed against, so the client can offer its video.
                "video_id": meta.get("video_id"),
            },
            status_code=200,
        )
    except FileNotFoundError:
        return JSONResponse(status_code=404, content={"error": "Lyrics not found"})


REPORT_STRETCH_S = 15


@router.post("/{track_id}/report")
def report_lyrics(track_id: str, request: Request, data: ReportRequest | None = None):
    """A singer says these lyrics look wrong: the admin's report list shows the song, and where in it they were
    (`position`, seconds) when they said so. Guests can report too."""
    if library.load_track(track_id) is None:
        return JSONResponse(status_code=404, content={"error": "Unknown track"})
    # One report per connection per song per stretch of the song per day, so pressing the button again at the same
    # moment changes nothing, while a different place in the song is another report.
    position = data.position if data else None
    address = request.client.host if request.client else "unknown"
    stretch = "" if position is None else int(position // REPORT_STRETCH_S)
    key = "lyrics_report:" + hashlib.sha256(f"{address}:{track_id}:{stretch}".encode()).hexdigest()
    if get_redis().set(key, 1, nx=True, ex=86400):
        lyrics_reports.report(track_id, position)
    return JSONResponse(content={"reported": True})


@router.get("/{track_id}/plain")
def get_plain_lyrics(track_id: str):
    file_path = get_lyrics_path(track_id)
    if not file_path:
        return JSONResponse(status_code=404, content={"error": "Lyrics not found"})
    with open(file_path, "r", encoding="utf-8") as f:
        plain_text = f.read()
    return PlainTextResponse(plain_text)


@router.post("/{track_id}/update")
def update_lyrics(track_id: str, data: UpdateLyricsRequest, _admin: dict = Depends(require_admin)):
    # Validate rich rows against the actual sheet before publishing any files.
    if data.lines is not None:
        from services.lyrics_sources import parse_lrc
        sheet = parse_lrc(data.content)
        nonempty = [line for line in data.lines if line.text.strip()]
        if len(sheet) != len(nonempty) or any(
            abs(t - line.time) > 0.011 or text != line.text.strip()
            for (t, text), line in zip(sheet, nonempty)
        ) or len({line.id for line in data.lines}) != len(data.lines):
            return JSONResponse(status_code=400, content={"error": "Line metadata does not match lyrics"})
    file_path = get_lyrics_path(track_id)
    if not file_path:
        file_path = os.path.join(LYRICS_DIR, f"{track_id}.lrc")
    with open(file_path, "w", encoding="utf-8") as f:
        f.write(data.content)
    r2.upload_path("lyrics", file_path)
    # Hand-edited lyrics are not ours to re-time automatically.
    meta = read_meta(track_id)
    if meta.get("confidence") == "unsynced":
        # The words had no timing and now have it: they are no longer "unsynced", and the plain copy
        # (kept only for lyrics nobody had timed) is redundant.
        meta = {**{k: v for k, v in meta.items() if k != "plain"}, "confidence": "synced"}
    if data.origin is not None:
        # A person chose this sheet: it is theirs now, and it no longer carries what the last one knew.
        meta = {k: v for k, v in meta.items() if k not in ("words", "word_source", "word_origin", "aligned", "audio_check", "plain", "notes", "lines")}
        meta = {**meta, "source": data.origin.source, "confidence": data.origin.confidence, "edited": True,
                "notes": data.origin.notes}
        write_meta(track_id, meta)
    if data.aligned is not None:
        meta = set_aligned(
            {**meta, "edited": True}, data.aligned.score,
            [(line.time, [(w.start, w.end, w.text) for w in line.words], line.guess) for line in data.aligned.lines],
        )
        if data.origin and data.origin.word_source and meta.get("word_source") == "aligned":
            meta = {**meta, "word_origin": data.origin.word_source}  # the words are still the provider's
        write_meta(track_id, meta)
    elif meta:
        meta = {**meta, "edited": True}
        write_meta(track_id, meta)
    if data.lines is not None:
        meta = {**meta, "edited": True, "lines": [line.model_dump() for line in data.lines]}
        write_meta(track_id, meta)
    elif meta.get("lines"):
        # Older/raw editors cannot keep independent vocal parts in sync after arbitrary edits.
        meta.pop("lines", None)
        write_meta(track_id, meta)
    if meta:
        r2.upload_path("lyrics-meta", os.path.join(LYRICS_DIR, f"{track_id}.meta.json"))
    return JSONResponse(content={"message": "Lyrics updated successfully"})
