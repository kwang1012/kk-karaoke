"""What other services call a recording, found by its ISRC: the one code a recording keeps on every release and service.

YouTube Music cannot be searched by ISRC, but the title another service lists it under (Deezer's "colors" for a song
Spotify calls 顏色) can be searched there. A service that does not know the code, or cannot be reached, is no evidence.
"""
import logging
import os
import re
import threading
import time
from typing import Any, Iterator, Optional

import httpx

from services import catalog

log = logging.getLogger("isrc")

_FORMAT = re.compile(r"^[A-Z]{2}[A-Z0-9]{3}\d{7}$")
_TTL_S = 7 * 24 * 3600


def clean(code: Optional[str]) -> Optional[str]:
    """The code in its standard form, or None when it is not one."""
    code = re.sub(r"[\s-]", "", code or "").upper()
    return code if _FORMAT.match(code) else None


def deezer(code: str) -> Optional[dict[str, Any]]:
    """Deezer's title, artist and length for the recording: {"titles": [...], "artist": str, "seconds": float}."""
    def find():
        try:
            data = httpx.get(f"https://api.deezer.com/track/isrc:{code}", timeout=6).json()
        except Exception as e:  # noqa: BLE001
            log.info("Deezer lookup failed for %s: %r", code, e)
            return None
        if not isinstance(data, dict) or data.get("error") or not data.get("title"):
            return None
        titles = [t for t in dict.fromkeys([data.get("title"), data.get("title_short")]) if t]
        return {"titles": titles, "artist": (data.get("artist") or {}).get("name") or "",
                "seconds": float(data.get("duration") or 0)}

    return catalog._cached(f"isrc-deezer:{code}", _TTL_S, find)


# MusicBrainz asks for one request a second and a User-Agent that says who is asking. Set MUSICBRAINZ_CONTACT to a URL or
# address to be reachable by them; nothing about the person singing is ever sent.
_MB_LOCK = threading.Lock()
_MB_GAP_S = 1.1
_MB_TRIES = 3
_mb_last = 0.0


def _mb_get(code: str) -> Optional[dict[str, Any]]:
    """MusicBrainz's answer for the code, one at a time and a second apart. When it is busy (503) it is asked again."""
    global _mb_last
    contact = os.environ.get("MUSICBRAINZ_CONTACT", "").strip()
    headers = {"User-Agent": f"KKaraoke/1.0 ({contact})" if contact else "KKaraoke/1.0"}
    for attempt in range(_MB_TRIES):
        with _MB_LOCK:
            wait = _MB_GAP_S - (time.monotonic() - _mb_last)
            if wait > 0:
                time.sleep(wait)
            try:
                response = httpx.get(f"https://musicbrainz.org/ws/2/isrc/{code}",
                                     params={"fmt": "json", "inc": "artist-credits"}, headers=headers, timeout=8)
            except Exception as e:  # noqa: BLE001
                log.info("MusicBrainz lookup failed for %s: %r", code, e)
                return None
            finally:
                _mb_last = time.monotonic()
        if response.status_code == 200:
            return response.json()
        if response.status_code == 404:
            return {"recordings": []}  # it does not know the code: an answer
        if response.status_code not in (429, 503):
            return None
        time.sleep(2 * (attempt + 1))  # busy: the same question again after a pause
    return None


def musicbrainz(code: str) -> Optional[dict[str, Any]]:
    """MusicBrainz's titles (often the original-language one), artist and length: the same shape as `deezer`."""
    def find():
        data = _mb_get(code)
        recordings = (data or {}).get("recordings") or []
        titles = [t for t in dict.fromkeys(r.get("title") for r in recordings) if t]
        if not titles:
            return None
        credit = (recordings[0].get("artist-credit") or [{}])[0]
        return {"titles": titles, "artist": credit.get("name") or "",
                "seconds": float(recordings[0].get("length") or 0) / 1000}

    return catalog._cached(f"isrc-musicbrainz:{code}", _TTL_S, find)


def others(code: str) -> Iterator[dict[str, Any]]:
    """What other services call the recording, one at a time, most useful first: the next is only asked for when the one
    before did not lead to the song."""
    for source in (deezer, musicbrainz):
        found = source(code)
        if found:
            yield found
