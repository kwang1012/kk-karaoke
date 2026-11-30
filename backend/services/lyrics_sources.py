"""
Find timed lyrics for a track, and say how far to trust them.

A "recording" is the unit that matters: lyrics are only correct for the audio
they were timed against. So instead of searching lyrics and audio separately and
hoping they line up, we resolve the track to one YouTube Music song first and
use its videoId for both the audio download and its lyrics.

Sources, best first (the first usable one wins):
  1. YouTube Music timed lyrics for that exact videoId  -- same recording by construction
  2. LRCLib by artist/title/duration                    -- LRCLib only answers when durations match
  3. LRCLib / NetEase searched by metadata             -- accepted only if title, artist and length fit
  4. Whisper listening to the vocal stem               -- only when nothing above has the song; timing is
                                                          measured from the audio, the words are a guess

Sources 1 and 2 are independent, so when both exist we compare them line by line.
Agreement is the strongest evidence we can get without listening to the audio.
"""
import json
import logging
import re
import statistics
import time
import unicodedata
from dataclasses import asdict, dataclass, field
from difflib import SequenceMatcher
from pathlib import Path
from typing import Literal, Optional

import opencc
from ytmusicapi import YTMusic

from services import audio_check, providers, transcribe, word_timing
from services.downloader import (
    _convert_lrc_to_traditional,
    to_traditional,
    _fetch_lrclib,
    _has_simplified_chinese,
    fetch_lrclib_record,
)
from managers import r2
from utils import LYRICS_DIR

log = logging.getLogger(__name__)

# verified:    two independent sources agree on the timing
# synced:      one source that is tied to the audio (same videoId, or LRCLib matched on duration)
# approximate: timing from a free-text search; may be for a different version of the song
# unsynced:    words only, no timing (shown as static text)
Confidence = Literal["verified", "synced", "approximate", "unsynced"]

# Two catalogs' lengths for the same song differ by a little (silence at the ends); beyond
# this it is a different cut.
MAX_DURATION_DIFF_S = 4
# Two sources "agree" when their matched lines sit within this of each other.
AGREE_TOLERANCE_S = 0.5
MIN_MATCHED_LINES = 5

Lines = list[tuple[float, str]]

_t2s = opencc.OpenCC("t2s").convert
_ytm: Optional[YTMusic] = None


def _client() -> YTMusic:
    global _ytm
    if _ytm is None:
        _ytm = YTMusic()
    return _ytm


@dataclass
class Recording:
    video_id: str
    title: str
    artist: str
    duration_s: Optional[int]


@dataclass
class Agreement:
    matched: int
    total: int
    median_delta_s: float  # other source minus ytm; the version offset between the two
    spread_s: float        # median absolute deviation of that offset

    @property
    def agrees(self) -> bool:
        return (
            self.matched >= MIN_MATCHED_LINES
            and abs(self.median_delta_s) <= AGREE_TOLERANCE_S
            and self.spread_s <= AGREE_TOLERANCE_S
        )


@dataclass
class LyricsResult:
    lrc: str
    source: str  # "ytmusic" | "lrclib" | "netease" | "whisper"
    confidence: Confidence
    video_id: Optional[str] = None
    agreement: Optional[Agreement] = None
    notes: list[str] = field(default_factory=list)
    # The video whose lyrics these were timed for, when that is not the recording they are used with
    # (a music video borrowing its studio song's lyrics): the timing may be a whole intro off.
    timed_for: Optional[str] = None
    # Per-word timing that came with the sheet (a provider that times every word), keyed like meta["words"].
    word_map: Optional[dict] = None
    lines: Optional[list[dict]] = None


# --- text helpers ---------------------------------------------------------------

def _norm(text: str) -> str:
    """Compare lines across sources: ignore case, punctuation, spacing and Chinese script."""
    text = _t2s(unicodedata.normalize("NFKC", text).lower())
    # The converter leaves 著 alone, but it is 着 in Simplified and in many Taiwanese sheets too.
    return re.sub(r"[\W_]+", "", text.replace("著", "着"))


def parse_lrc(lrc: str) -> Lines:
    out: Lines = []
    for line in lrc.splitlines():
        m = re.match(r"\[(\d+):(\d+(?:\.\d+)?)\](.*)", line.strip())
        if m and m.group(3).strip():
            out.append((int(m.group(1)) * 60 + float(m.group(2)), m.group(3).strip()))
    return out


def format_lrc(lines: Lines) -> str:
    def stamp(t: float) -> str:
        return f"[{int(t // 60):02d}:{t % 60:05.2f}]"
    return "\n".join(f"{stamp(t)}{text}" for t, text in lines)


# --- cross-source check ---------------------------------------------------------

def compare_timing(ref: Lines, other: Lines) -> Optional[Agreement]:
    """
    Pair lines of the two sources in order and measure how far apart their start times are.

    Pairing is monotonic on purpose: choruses repeat, and pairing each line with its
    best text match would match it to the wrong repeat and fake a large spread.
    """
    a = [_norm(text) for _, text in ref]
    b = [_norm(text) for _, text in other]
    deltas: list[float] = []
    for tag, i1, i2, j1, j2 in SequenceMatcher(None, a, b, autojunk=False).get_opcodes():
        if tag == "equal":
            deltas += [other[j][0] - ref[i][0]
                       for i, j in zip(range(i1, i2), range(j1, j2)) if len(a[i]) >= 2]
    if not deltas:
        return None
    median = statistics.median(deltas)
    spread = statistics.median(abs(d - median) for d in deltas)
    return Agreement(len(deltas), len(ref), round(median, 2), round(spread, 2))


# --- sources --------------------------------------------------------------------

def _same_artist(wanted: list[str], got: list[str]) -> bool:
    """Title and length are not enough: many unrelated songs are called "Dynamite"."""
    for w in map(_norm, wanted):
        for g in map(_norm, got):
            if w and g and (w in g or g in w or SequenceMatcher(None, w, g).ratio() >= 0.7):
                return True
    return False


def _is_cjk(text: str) -> bool:
    return any("\u3040" <= ch <= "\u30ff" or "\u3400" <= ch <= "\u9fff" or "\uac00" <= ch <= "\ud7af"
               for ch in text)


def _artist_in_other_script(wanted: list[str], got: list[str]) -> bool:
    """
    A video channel says "Nine Chen", the song says "陳零九": names cannot be compared, but every
    one of them being written in a different script is not evidence of a different artist.
    "BTS" against "Calvin Sparks" is (both Latin, and they differ).
    """
    # A name with no letters ("5566") is written in no script, so it says nothing about who the artist is.
    def written(name: str) -> bool:
        return any(ch.isalpha() for ch in name)

    return bool(wanted and got) and all(written(w) and written(g) and _is_cjk(w) != _is_cjk(g)
                                        for w in wanted for g in got)


# A music video runs longer than the studio cut it was made from (an intro, an outro, some talking)
# but sings the same song; this is how far apart the two may be.
SIBLING_MAX_DIFF_S = 45
# How far the audio check looks for the offset of a sheet that was timed for another recording.
SIBLING_SEARCH_S = SIBLING_MAX_DIFF_S + 15


def _mmss(seconds: Optional[float]) -> str:
    return "?" if not seconds else f"{int(seconds) // 60}:{int(seconds) % 60:02d}"


def sibling_songs(
    title: str, artists: list[str], duration_s: Optional[float], video_id: Optional[str],
    *, max_diff: float = SIBLING_MAX_DIFF_S, limit: int = 6,
) -> list[Recording]:
    """
    Other YouTube Music songs that are this song: the studio recording of a music video, whose lyrics
    YouTube Music has timed even though it has none for the video. Same title, same artist (in any
    script), and a length near this one's.
    """
    if not artists:
        return []
    hits: list = []
    for name in artists[:3]:  # the first may be a romanized channel name that finds nothing
        try:
            hits += _client().search(f"{name} {title}", filter="songs", limit=limit)
        except Exception as e:  # noqa: BLE001
            log.warning("YT Music sibling lookup failed for %r: %r", title, e)
            providers.note_unavailable("ytmusic")
    wanted = providers.title_variants(title)
    wanted_folded = {_norm(w) for w in wanted} - {""}
    found: list[Recording] = []
    for hit in hits:
        vid = hit.get("videoId")
        if not vid or vid == video_id or any(f.video_id == vid for f in found) or not providers._title_fits(wanted, hit.get("title") or "", _norm):
            continue
        # Containment is fine for a provider search, but a sibling is the same song: "情歌" is not "怪情歌".
        if _norm(hit.get("title") or "") not in wanted_folded:
            continue
        names = [a["name"] for a in hit.get("artists") or [] if a.get("name")]
        if not (_same_artist(artists, names) or _artist_in_other_script(artists, names)):
            continue
        got = hit.get("duration_seconds")
        if duration_s and got and abs(got - duration_s) > max_diff:
            continue
        found.append(Recording(vid, hit.get("title") or "", names[0] if names else "", got))
    return found


KOREAN_HINT_DIFF_S = 10


def is_korean_song(title: str, names: list[str], duration_s: Optional[float]) -> bool:
    """
    Whether this song is Korean. Hangul in the title or artist says so; "BIGBANG - Haru Haru" does
    not, but YouTube Music lists the same recording as "하루하루 Haru Haru".
    """
    if providers.wants_korean(title, names):
        return True
    if not names:
        return False
    try:
        hits = _client().search(f"{names[0]} {title}", filter="songs", limit=6)
    except Exception as e:  # noqa: BLE001
        log.warning("YT Music language lookup failed for %r: %r", title, e)
        return False
    wanted = providers.title_variants(title)
    for hit in hits:
        got = hit.get("duration_seconds")
        if duration_s and got and abs(got - duration_s) > KOREAN_HINT_DIFF_S:
            continue
        hit_names = [a["name"] for a in hit.get("artists") or [] if a.get("name")]
        if (providers.wants_korean(hit.get("title") or "", [])
                and providers._title_fits(wanted, hit.get("title") or "", _norm)
                and _same_artist(names, hit_names)):
            return True
    return False


def video_duration_s(video_id: str) -> Optional[int]:
    """A recording's length from YouTube Music, for tracks queued without one."""
    try:
        length = _client().get_watch_playlist(video_id, limit=1)["tracks"][0].get("length") or ""
        seconds = 0
        for part in length.split(":"):
            seconds = seconds * 60 + int(part)
        return seconds or None
    except Exception as e:  # noqa: BLE001
        log.warning("YT Music length lookup failed for %s: %r", video_id, e)
        return None


def artist_aliases(
    title: str, artists: list[str], duration_s: Optional[float], recording: Optional[Recording]
) -> list[str]:
    """
    Every name this song's artist goes by. Lyric sites index "陳零九", while a music video
    channel may call the same artist "Nine Chen", and a search under the wrong
    one finds nothing. Names come from the recording itself and from the YouTube Music song
    with the same title and length.
    """
    names = [*artists]
    if recording and recording.artist:
        names.append(recording.artist)
    if artists:
        want = _norm(title)
        # A music video can run well past its studio cut, and a search that leads with a romanized channel
        # name may not list that cut at all: failing that, look the title up alone, for a close length.
        for query, max_diff, exact in ((f"{artists[0]} {title}", MAX_DURATION_DIFF_S, False),
                                       (title, SIBLING_MAX_DIFF_S, True)):
            found = False
            try:
                hits = _client().search(query, filter="songs", limit=5)
            except Exception as e:  # noqa: BLE001
                log.warning("YT Music alias lookup failed for %r: %r", title, e)
                hits = []
            for hit in hits:
                have = _norm(hit.get("title") or "")
                if (have != want) if exact else (want not in have and have not in want):
                    continue
                got = hit.get("duration_seconds")
                if duration_s and got and abs(got - duration_s) > max_diff:
                    continue
                hit_names = [a["name"] for a in hit.get("artists") or [] if a.get("name")]
                if _same_artist(artists, hit_names) or _artist_in_other_script(artists, hit_names):
                    names += hit_names
                    found = True
            if found:
                break
    return [n for n in dict.fromkeys(n.strip() for n in names) if n]


def fetch_ytmusic_lines(video_id: str) -> Optional[Lines]:
    try:
        browse_id = _client().get_watch_playlist(video_id).get("lyrics")
        if not browse_id:
            return None
        res = _client().get_lyrics(browse_id, timestamps=True)
    except Exception as e:  # noqa: BLE001
        log.warning("YT Music lyrics failed for %s: %r", video_id, e)
        providers.note_unavailable("ytmusic")
        return None
    if not res or not res.get("hasTimestamps"):
        return None
    lines = [(line.start_time / 1000, line.text.strip())
             for line in res["lyrics"] if line.text.strip()]
    return lines or None


# --- ladder ---------------------------------------------------------------------

def _names(artist: "str | list[str]") -> list[str]:
    return [artist] if isinstance(artist, str) else list(artist)


def _is_header(text: str, title: str, names: list[str]) -> bool:
    """Providers open a sheet with a "title - artist" line that is not sung."""
    folded = _norm(text)
    return bool(_norm(title)) and _norm(title) in folded and any(_norm(n) and _norm(n) in folded for n in names)


def _word_result(entry: "providers.Entry", video_id: Optional[str], title: str = "",
                 names: Optional[list[str]] = None) -> LyricsResult:
    """A sheet made from a word-timed entry, keeping its words in the sheet's own script."""
    wl = [l for l in entry.lyric_lines or entry.word_lines or [] if l.text.strip()
          and not word_timing.is_credit_line(l.text)]
    if wl and _is_header(wl[0].text, title, names or []):
        wl = wl[1:]
    result = _finish(LyricsResult(
        format_lrc([(l.start, l.text.strip()) for l in wl]), entry.source, "synced", video_id,
        notes=[f"Timed by {entry.source}"]))
    words: dict[str, Words] = {}
    rich = []
    for index, ((start, text), line) in enumerate(zip(parse_lrc(result.lrc), wl)):
        pieces = split_by_words(text, [w[2] for w in line.words]) if line.words else None
        timed = [(round(s, 2), round(e, 2), piece) for (s, e, _), piece in zip(line.words, pieces)] if pieces else []
        # Legacy consumers keep their time map; rich lines have independent words even at identical times.
        if timed:
            words.setdefault(_cs(start), timed)
        rich.append({"id": line.line_id or f"line-{index}", "time": start, "text": text,
                     "end": round(line.end, 2) if line.end is not None else None,
                     "singer": line.singer, "role": line.role,
                     "words": [{"start": s, "end": e, "text": t} for s, e, t in timed] or None})
    result.word_map = words or None
    result.lines = rich if entry.lyric_lines else None
    return result


def find_lyrics(
    title: str,
    artist: "str | list[str]",
    album: Optional[str],
    duration_s: Optional[float],
    recording: Optional[Recording],
    korean: Optional[bool] = None,
    skip_ytmusic: bool = False,
) -> Optional[LyricsResult]:
    """
    Walk the ladder. Returns None when no source has timed lyrics. `korean`: known from the audio.
    `skip_ytmusic`: its sheet for this recording was found to be in the wrong language, so look elsewhere.
    """
    names = [n for n in _names(artist) if n]
    video_id = recording.video_id if recording else None
    if korean is None:
        korean = is_korean_song(title, names, duration_s)

    # The finest sync first: a provider that times every word, if it has this recording.
    word_entry = providers.find_word_entry(title, names, duration_s, fold=_norm, same_artist=_same_artist,
                                           other_script=_artist_in_other_script, video_id=video_id, korean=korean)
    if word_entry:
        return _word_result(word_entry, video_id, title, names)

    ytm_lines = fetch_ytmusic_lines(video_id) if video_id and not skip_ytmusic else None

    length = round(duration_s) if duration_s else None
    variants = providers.title_variants(title)
    lrclib_text = None
    for variant in variants:
        for name in names:
            lrclib_text = _fetch_lrclib(variant, name, album, length)
            if lrclib_text:
                break
        if lrclib_text:
            break
    if lrclib_text and providers.is_unusable_lyrics(lrclib_text, korean):
        log.info("LRCLib has %r as unusable words (romanized, Japanese, or an instrumental notice); looking elsewhere", title)
        lrclib_text = None
    lrclib_lines = parse_lrc(lrclib_text) if lrclib_text else None

    if ytm_lines:
        result = LyricsResult(format_lrc(ytm_lines), "ytmusic", "synced", video_id)
        if lrclib_lines:
            result.agreement = compare_timing(ytm_lines, lrclib_lines)
            if result.agreement and result.agreement.agrees:
                result.confidence = "verified"
            elif result.agreement:
                result.notes.append("LRCLib is timed differently; using YouTube Music, which matches the audio")
        return _finish(result)

    if lrclib_lines and lrclib_text:
        # LRCLib's /api/get only answers when the duration matches, so a known duration
        # is what makes this one tied to the audio rather than a guess.
        confidence: Confidence = "synced" if duration_s else "approximate"
        return _finish(LyricsResult(lrclib_text, "lrclib", confidence, video_id))

    entry = providers.find_entry(title, names, duration_s, fold=_norm, same_artist=_same_artist,
                                 other_script=_artist_in_other_script, korean=korean)
    if entry and entry.synced and parse_lrc(entry.synced):
        if entry.lyric_lines:
            result = _word_result(entry, video_id, title, names)
            if entry.loose_artist:
                result.confidence = "approximate"
            return result
        note = f"Matched on {entry.source} by title, artist and length"
        if entry.loose_artist:
            note += f" (artist is written differently: {entry.artists[0]})"
        return _finish(LyricsResult(entry.synced, entry.source, "approximate" if entry.loose_artist else "synced",
                                    video_id, notes=[note]))

    # A music video has no timed lyrics of its own, but its studio recording usually does.
    siblings = sibling_songs(title, names, duration_s, video_id) if recording else []
    for sibling in siblings:
        lines = fetch_ytmusic_lines(sibling.video_id)
        if lines:
            return _finish(LyricsResult(
                format_lrc(lines), "ytmusic", "approximate", video_id,
                notes=[f"Timed for the studio recording ({_mmss(sibling.duration_s)}); this one is "
                       f"{_mmss(duration_s)}, so the timing may be offset"],
                timed_for=sibling.video_id))
    # The providers match on length, so a video longer than its studio cut finds nothing above: ask again
    # with the studio cut's length. Its timing is then for that cut, and the audio check moves it.
    for sibling in siblings:
        if not sibling.duration_s:
            continue
        entry = providers.find_entry(title, names, sibling.duration_s, fold=_norm, same_artist=_same_artist,
                                     other_script=_artist_in_other_script, korean=korean)
        if entry and entry.synced and parse_lrc(entry.synced):
            return _finish(LyricsResult(
                entry.synced, entry.source, "approximate", video_id,
                notes=[f"Matched on {entry.source} for the studio recording ({_mmss(sibling.duration_s)}); this one is "
                       f"{_mmss(duration_s)}, so the timing may be offset"],
                timed_for=sibling.video_id))
    return None


# A provider that errors looks like one without the song. When none had it and some could not be asked,
# the song may well exist: ask again shortly before settling for a transcript.
OUTAGE_ATTEMPTS = 3
OUTAGE_PAUSE_S = 20.0


def find_lyrics_checked(*args, finder=None, **kwargs) -> tuple[Optional[LyricsResult], list[str]]:
    """
    `find_lyrics`, asked again (with a growing pause) while nothing was found and some provider could
    not be reached. Returns the result and the providers that were still down on the last try:
    an empty list with no result means every provider answered and none had the song.
    """
    down: set = set()
    for attempt in range(OUTAGE_ATTEMPTS):
        with providers.watch_outages() as down:
            result = (finder or find_lyrics)(*args, **kwargs)
        if result or not down:
            return result, sorted(down)
        if attempt + 1 < OUTAGE_ATTEMPTS:
            log.info("No lyrics, and %s could not be asked; trying again in %.0fs", sorted(down), OUTAGE_PAUSE_S * 2 ** attempt)
            time.sleep(OUTAGE_PAUSE_S * 2 ** attempt)
    return None, sorted(down)


@dataclass
class PlainLyrics:
    text: str
    source: str
    video_id: Optional[str] = None


def find_plain_lyrics(
    title: str,
    artist: "str | list[str]",
    album: Optional[str],
    duration_s: Optional[float],
    recording: Optional[Recording],
    korean: Optional[bool] = None,
) -> Optional[PlainLyrics]:
    """Last resort when nothing is timed: the words alone are still worth showing."""
    video_id = recording.video_id if recording else None
    text, source = None, ""
    if video_id:
        text, source = fetch_ytmusic_plain(video_id), "ytmusic"
    names = [n for n in _names(artist) if n]
    if korean is None:
        korean = is_korean_song(title, names, duration_s)
    for variant in providers.title_variants(title):
        for name in names:
            if text:
                break
            record = fetch_lrclib_record(variant, name, album, round(duration_s) if duration_s else None)
            text, source = (record or {}).get("plainLyrics"), "lrclib"
            if text and providers.is_unusable_lyrics(text, korean):
                text = None
    if not text:
        entry = providers.find_entry(title, names, duration_s, fold=_norm, same_artist=_same_artist,
                                     other_script=_artist_in_other_script, want="plain", korean=korean)
        if entry:
            text, source = entry.plain or None, entry.source
    if not text:
        text, source = providers.lyrics_ovh_plain(title, names), "ovh"
    if not text or not text.strip() or providers.is_unusable_lyrics(text, korean):
        return None
    text = text.strip()
    if _has_simplified_chinese(text):
        text = to_traditional(text)
    return PlainLyrics(text, source, video_id)


def fetch_ytmusic_plain(video_id: str) -> Optional[str]:
    try:
        browse_id = _client().get_watch_playlist(video_id).get("lyrics")
        res = _client().get_lyrics(browse_id) if browse_id else None
    except Exception as e:  # noqa: BLE001
        log.warning("YT Music plain lyrics failed for %s: %r", video_id, e)
        providers.note_unavailable("ytmusic")
        return None
    text = res.get("lyrics") if res else None
    return text if isinstance(text, str) else None


def _finish(result: LyricsResult) -> LyricsResult:
    result.lrc = _without_credits(result.lrc)
    if _has_simplified_chinese(result.lrc):
        result.lrc = _convert_lrc_to_traditional(result.lrc)
    return result


def _without_credits(lrc: str) -> str:
    """Providers list who wrote and mixed the song as lyric lines with made-up timestamps."""
    kept = []
    for line in lrc.splitlines():
        m = re.match(r"\[\d+:\d+(?:\.\d+)?\](.*)", line.strip())
        if m and word_timing.is_credit_line(m.group(1)):
            continue
        kept.append(line)
    return "\n".join(kept)


# --- persistence ----------------------------------------------------------------

def _meta_path(track_id: str) -> Path:
    return Path(LYRICS_DIR, f"{track_id}.meta.json")


def save_result(track_id: str, result: LyricsResult) -> None:
    path = Path(LYRICS_DIR, f"{track_id}.lrc")
    path.write_text(result.lrc, encoding="utf-8")
    r2.upload_path("lyrics", path)
    meta = asdict(result)
    meta.pop("lrc")
    word_map = meta.pop("word_map", None)
    if word_map:
        meta["words"] = word_map
        meta["word_source"] = result.source
    write_meta(track_id, meta)


def write_meta(track_id: str, meta: dict) -> None:
    _meta_path(track_id).write_text(json.dumps(meta, ensure_ascii=False), encoding="utf-8")
    r2.upload_path("lyrics-meta", _meta_path(track_id))


def save_plain(track_id: str, plain: PlainLyrics) -> None:
    """Words without timing live in the sidecar: the .lrc file only ever holds timed lines."""
    write_meta(track_id, {
        "source": plain.source, "confidence": "unsynced", "video_id": plain.video_id,
        "notes": ["No timed lyrics found; showing the words only"], "plain": plain.text,
    })


def read_meta(track_id: str, fresh: bool = True) -> dict:
    """Sidecar for a track's lyrics; empty for tracks fetched before the ladder existed.
    `fresh=False` when the caller has just refreshed every sidecar (a list)."""
    from managers import catalog
    asset = catalog.asset(track_id, "lyrics-meta")
    return asset["metadata"] if asset and asset["state"] in ("ready", "pending") else {}


# --- check against the audio ----------------------------------------------------

def shift_lrc(lrc: str, offset_s: float) -> str:
    """Move every timestamp by `offset_s`, leaving headers and text alone."""
    def move(m: re.Match) -> str:
        t = max(0.0, int(m.group(1)) * 60 + float(m.group(2)) + offset_s)
        return f"[{int(t // 60):02d}:{t % 60:05.2f}]"
    return re.sub(r"\[(\d+):(\d+(?:\.\d+)?)\]", move, lrc)


def verify_against_audio(track_id: str, vocal_path: str) -> Optional[audio_check.AudioCheck]:
    """
    Measure the saved lyrics against the vocal stem, then record what we learned.

    Only lyrics the ladder fetched are touched (they have a sidecar), and only once:
    a sheet someone has edited by hand, or that already went through this, is theirs.
    """
    meta = read_meta(track_id)
    lrc_path = r2.local("lyrics", track_id)
    if not meta or meta.get("edited") or "audio_check" in meta or not lrc_path.exists():
        return None
    if meta.get("source") == "whisper":
        return None  # its timing was measured from this audio: agreeing with itself proves nothing

    lrc = lrc_path.read_text(encoding="utf-8")
    check = audio_check.check_file(vocal_path, [t for t, _ in parse_lrc(lrc)],
                                   *((SIBLING_SEARCH_S, audio_check.MIN_Z_WIDE) if meta.get("timed_for") else ()))
    if check is None:
        print(f"WARNING: could not read the vocal stem {vocal_path} for {track_id}: lyric timing was not checked")
        return None

    meta["audio_check"] = asdict(check)
    if check.status == "confirmed":
        meta["confidence"] = "verified"
    elif check.status == "corrected":
        lrc_path.write_text(shift_lrc(lrc, check.offset_s), encoding="utf-8")
        r2.upload_path("lyrics", lrc_path)
        if meta.get("words"):
            meta["words"] = _shift_words(meta["words"], check.offset_s)
        for line in meta.get("lines") or []:
            line["time"] = round(max(0, line["time"] + check.offset_s), 2)
            if line.get("end") is not None:
                line["end"] = round(max(line["time"], line["end"] + check.offset_s), 2)
            for word in line.get("words") or []:
                word["start"] = round(max(0, word["start"] + check.offset_s), 2)
                word["end"] = round(max(word["start"], word["end"] + check.offset_s), 2)
        meta["confidence"] = "synced"
    elif check.status == "mismatch":
        meta["confidence"] = "approximate"
    write_meta(track_id, meta)
    return check


# --- word-level timing ----------------------------------------------------------

# A word timing is only believed when its lines sit this close to the sheet's, and
# consistently so (a constant offset is fine, scatter is a different version).
WORDS_MAX_OFFSET_S = 3.0
WORDS_LINE_TOLERANCE_S = 1.0
WORDS_MIN_LINES = 5

Words = list[tuple[float, float, str]]


def _cs(t: float) -> str:
    return str(int(round(t * 100)))


def split_by_words(line: str, word_texts: list[str]) -> Optional[list[str]]:
    """
    Cut `line` into pieces matching the words' lengths, keeping the sheet's own characters
    (its script and punctuation) rather than the word source's.
    """
    targets = [len(_norm(w)) for w in word_texts]
    if sum(targets) != len(_norm(line)):
        return None
    pieces, i = [], 0
    for n in targets:
        piece, count = "", 0
        while i < len(line) and count < n:
            piece += line[i]
            count += len(_norm(line[i]))
            i += 1
        while i < len(line) and not _norm(line[i]):  # punctuation and spaces trail their word
            piece += line[i]
            i += 1
        pieces.append(piece)
    if i < len(line):
        pieces[-1] += line[i:]
    return pieces


WORDS_MAX_MERGED_LINES = 4
WORDS_MAX_SKIPPED_LINES = 6


def _pair_lines(sheet_text: list[str], word_text: list[str]) -> list[tuple[int, int, int]]:
    """
    (sheet line, first, last word line) wherever the same text appears, in order. Sources
    break lines differently, so a sheet line may be one word line or several joined.
    """
    pairs: list[tuple[int, int, int]] = []
    j = 0
    for i, target in enumerate(sheet_text):
        if len(target) < 2:
            continue
        for start in range(j, min(j + WORDS_MAX_SKIPPED_LINES, len(word_text))):
            acc, hit = "", None
            for end in range(start, min(start + WORDS_MAX_MERGED_LINES, len(word_text))):
                acc += word_text[end]
                if acc == target:
                    hit = end
                    break
                if not target.startswith(acc):
                    break
            if hit is not None:
                pairs.append((i, start, hit))
                j = hit + 1
                break
    return pairs


def match_words(sheet: Lines, word_lines: list[word_timing.WordLine]) -> dict[str, Words]:
    """Words for each sheet line they agree with, in the sheet's own timebase."""
    pairs = _pair_lines([_norm(text) for _, text in sheet], [_norm(l.text) for l in word_lines])
    if len(pairs) < WORDS_MIN_LINES:
        return {}
    deltas = [word_lines[js].start - sheet[i][0] for i, js, _ in pairs]
    median = statistics.median(deltas)
    spread = statistics.median(abs(d - median) for d in deltas)
    if abs(median) > WORDS_MAX_OFFSET_S or spread > AGREE_TOLERANCE_S:
        return {}

    out: dict[str, Words] = {}
    for (i, js, je), delta in zip(pairs, deltas):
        if abs(delta - median) > WORDS_LINE_TOLERANCE_S:
            continue
        words = [w for l in word_lines[js:je + 1] for w in l.words]
        pieces = split_by_words(sheet[i][1], [w[2] for w in words])
        if pieces is None:
            continue
        out[_cs(sheet[i][0])] = [
            (round(s - median, 2), round(e - median, 2), piece)
            for (s, e, _), piece in zip(words, pieces)
        ]
    # A handful of lucky lines is not a word timing for this recording.
    return out if len(out) >= WORDS_MIN_LINES else {}


def add_word_timing(track_id: str, title: str, artists: list[str], duration_s: Optional[float]) -> int:
    """Attach NetEase's word timings to the saved sheet. Returns how many lines got words."""
    meta = read_meta(track_id)
    lrc_path = r2.local("lyrics", track_id)
    if not meta or meta.get("edited") or "words" in meta or not lrc_path.exists():
        return 0
    sheet = parse_lrc(lrc_path.read_text(encoding="utf-8"))
    word_lines = word_timing.find_netease_lines(
        title, duration_s,
        artist_ok=lambda names: (not artists or _same_artist(artists, names)
                                 or _artist_in_other_script(artists, names)),
        fold=_norm,
    )
    words = match_words(sheet, word_lines) if word_lines else {}
    meta["words"] = words  # empty is recorded too, so we do not ask again
    if words:
        meta["word_source"] = "netease"
    write_meta(track_id, meta)
    return len(words)


def details_for_line(meta: dict, index: int, time: float, text: str) -> dict:
    """Rich data belongs to this exact row, never another line sharing its timestamp."""
    lines = meta.get("lines") or []
    if index >= len(lines):
        return {}
    line = lines[index]
    if abs(line["time"] - time) > 0.011 or line["text"] != text:
        return {}
    return {k: v for k, v in line.items() if k not in ("time", "text")}


def words_for_line(meta: dict, start_s: float) -> Optional[list[dict]]:
    """The words of the line that starts at `start_s`, if we have them."""
    words = meta.get("words") or {}
    # A hand edit puts the sheet out of step with a provider's words, but not with words that were
    # aligned to this very sheet: the editor only keeps those for lines it left alone.
    if (meta.get("edited") and meta.get("word_source") != ALIGNED) or not words:
        return None
    cs = int(round(start_s * 100))
    for key in (cs, cs - 1, cs + 1, cs - 2, cs + 2):
        found = words.get(str(key))
        if found:
            return [{"start": s, "end": e, "text": t} for s, e, t in found]
    return None


def is_guess(meta: dict, start_s: float) -> bool:
    """Whether the line that starts at `start_s` was placed by guesswork when the sheet was aligned."""
    guessed = (meta.get("aligned") or {}).get("guessed") or []
    return int(round(start_s * 100)) in guessed


# Word timing measured by aligning the sheet to the vocals (rather than taken from a provider).
ALIGNED = "aligned"


def set_aligned(meta: dict, score: Optional[float], lines: list[tuple[float, list[tuple[float, float, str]], bool]]) -> dict:
    """
    `meta` with the result of an accepted alignment recorded: each line's (start, words, guess).
    Words are kept per line, keyed like a provider's, under their own source so that the hand-edit
    flag that disables a provider's words leaves them alone. No lines clears it again.
    """
    out = {k: v for k, v in meta.items() if k != "aligned"}
    words = {_cs(t): [list(w) for w in ws] for t, ws, _ in lines if ws}
    guessed = sorted({int(_cs(t)) for t, _, guess in lines if guess})
    if words:
        # Words that came from a provider and survived an edit on the lines left alone are filed as
        # aligned (they are tied to this exact sheet now), but remember whose they were.
        previous = out.get("word_source")
        if previous and previous != ALIGNED:
            out["word_origin"] = previous
        out["words"], out["word_source"] = words, ALIGNED
    elif out.get("word_source") == ALIGNED:
        out.pop("words", None)
        out.pop("word_source", None)
        out.pop("word_origin", None)
    if words or guessed:
        out["aligned"] = {"score": score, "guessed": guessed}
    return out


def _shift_words(words: dict, offset_s: float) -> dict:
    return {
        _cs(int(k) / 100 + offset_s): [[round(s + offset_s, 2), round(e + offset_s, 2), t] for s, e, t in v]
        for k, v in words.items()
    }


# --- the language that is sung ---------------------------------------------------

def sheet_is_wrong_language(track_id: str, vocal_path: str) -> bool:
    """
    A provider filed the Japanese version of a Korean song under the same name. Metadata cannot
    always tell (a Latin title, a Latin artist), but the singing can: a saved sheet that is mostly
    Japanese over vocals that are Korean is the wrong sheet. Only fetched sheets are judged.
    """
    meta = read_meta(track_id)
    lrc_path = r2.local("lyrics", track_id)
    if not meta or meta.get("edited") or meta.get("source") == "whisper" or not lrc_path.exists():
        return False
    if not providers.is_japanese_version(lrc_path.read_text(encoding="utf-8")):
        return False
    return transcribe.sung_language(vocal_path) == "ko"


def _script_of(text: str) -> Optional[str]:
    """The script most of a sheet's letters are in: latin, han, kana or hangul. None when it is mixed or empty."""
    counts = {"latin": 0, "han": 0, "kana": 0, "hangul": 0}
    for ch in text:
        if "a" <= ch.lower() <= "z":
            counts["latin"] += 1
        elif "\u3040" <= ch <= "\u30ff":
            counts["kana"] += 1
        elif "\u3400" <= ch <= "\u9fff":
            counts["han"] += 1
        elif "\uac00" <= ch <= "\ud7af":
            counts["hangul"] += 1
    total = sum(counts.values())
    if total < 30:
        return None
    script, n = max(counts.items(), key=lambda kv: kv[1])
    return script if n / total >= 0.8 else None


def sheet_script_mismatch(track_id: str, vocal_path: str) -> bool:
    """
    The sheet is in another language than the singing. YouTube Music lists JJ Lin's Mandarin 穿越 as
    "Stay" and attaches English words to it: the title cannot tell, the voice can. Only fetched sheets
    are judged, and only the clear cases: Latin words over Chinese, Japanese or Korean singing, or the
    other way round.
    """
    meta = read_meta(track_id)
    lrc_path = r2.local("lyrics", track_id)
    if not meta or meta.get("edited") or meta.get("source") == "whisper" or not lrc_path.exists():
        return False
    script = _script_of(lrc_path.read_text(encoding="utf-8"))
    if script is None:
        return False
    # Cheap tests first: the sung language needs Whisper, so ask it only when the sheet could be wrong either way.
    sung = transcribe.sung_language(vocal_path)
    if sung is None:
        return False
    if script == "latin":
        return sung in ("zh", "yue", "ja", "ko")
    return sung == "en"


# --- looking again --------------------------------------------------------------

def discard_lyrics(track_id: str) -> None:
    """
    Forget a track's lyrics and what was learned about them (including hand edits), keeping only
    which recording it is. Removed from R2 too, or the next sync would bring them back.
    """
    from managers import r2  # imported here: r2 reads storage paths at import time

    video_id = read_meta(track_id).get("video_id")
    Path(LYRICS_DIR, f"{track_id}.lrc").unlink(missing_ok=True)
    _meta_path(track_id).unlink(missing_ok=True)
    r2.delete_path("lyrics", f"{track_id}.lrc")
    r2.delete_path("lyrics-meta", f"{track_id}.meta.json")
    if video_id:
        write_meta(track_id, {"video_id": video_id})


def lyrics_summary(track_id: str) -> dict:
    """What a track's lyrics are, in a few fields: for a client that wants to say what it found."""
    meta = read_meta(track_id)
    from managers import catalog
    asset = catalog.asset(track_id, "lyrics")
    lines = asset["metadata"].get("lines", 0) if asset and asset["state"] == "ready" else 0
    return {
        "has_lyrics": lines > 0, "lines": lines, "has_plain": bool(meta.get("plain")),
        "source": meta.get("source"), "confidence": meta.get("confidence"), "notes": meta.get("notes") or [],
        "edited": bool(meta.get("edited")), "has_words": bool(meta.get("words")) or any(line.get("words") for line in meta.get("lines") or []),
        "word_source": meta.get("word_source"), "word_origin": meta.get("word_origin"), "audio_check": meta.get("audio_check"),
        "aligned": meta.get("aligned") and {"score": meta["aligned"].get("score"), "guessed": len(meta["aligned"].get("guessed") or [])},
        "video_id": meta.get("video_id"),
    }


_VOCAL_MARKER = re.compile(
    r"^\s*(?:(?P<label>男聲|男声|女聲|女声|合唱|男|女|合)\s*[:：]|"
    r"[（(【\[]\s*(?P<bracket>男聲|男声|女聲|女声|合唱|男|女|合)\s*[）)】\]])\s*(?P<text>.*)$"
)


def normalize_vocal_markers(lines: list[dict]) -> list[dict]:
    """Turn explicit LRC singer headings/prefixes into parts, including in old cached sheets.

    A standalone marker applies until the next marker. No parts are inferred from unmarked
    text or artist credits. Existing structured assignments take precedence.
    """
    out = []
    singer = None
    for index, line in enumerate(lines):
        # Previously saved assignments may carry the longer labels too.
        part = line.get("singer")
        short_name = {"男聲": "男", "男声": "男", "女聲": "女", "女声": "女"}.get((part or {}).get("name"))
        if short_name:
            line = {**line, "singer": {**part, "name": short_name}}
        match = _VOCAL_MARKER.match(line["text"])
        text = line["text"]
        if match:
            label = match.group("label") or match.group("bracket")
            if label.startswith("男"):
                singer = {"id": "lrc-male", "kind": "person", "slot": 1, "name": "男"}
            elif label.startswith("女"):
                singer = {"id": "lrc-female", "kind": "person", "slot": 2, "name": "女"}
            else:
                singer = {"id": "lrc-together", "kind": "group", "slot": 0}
            text = match.group("text").strip()
            if not text:
                continue  # A singer heading is not a sung line or an instrumental gap.
        if not singer:
            out.append(line)
            continue
        normalized = {**line, "id": line.get("id") or f"lrc-{index}", "text": text,
                      "singer": line.get("singer") or singer}
        if text != line["text"]:
            # Romanization and word tokens may include the literal prefix. Do not render it again.
            normalized["romanized"] = None
            if "".join(w["text"] for w in line.get("words") or []).strip() != text:
                normalized["words"] = None
        out.append(normalized)
    return out
