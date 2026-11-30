from routes import imports
from routes.imports import MatchRequest


def test_a_song_with_no_recording_is_reported_missing(monkeypatch):
    monkeypatch.setattr(imports.charts, "_resolve", lambda entry: None)
    assert imports.match_song(MatchRequest(title="x")) == {"track": None, "ready": False, "processing": False}


def test_a_ready_song_is_not_processed_again(monkeypatch):
    sent = []
    monkeypatch.setattr(imports.charts, "_resolve", lambda entry: {"id": "abcdefghijk", "name": "A", "artists": []})
    monkeypatch.setattr(imports.catalog, "is_ready", lambda track_id: True)
    monkeypatch.setattr(imports, "send_process_request", lambda track: sent.append(track))
    result = imports.match_song(MatchRequest(title="A", process=True))
    assert result["ready"] and not result["processing"] and not sent


def test_an_unprepared_song_is_sent_once_for_a_while(monkeypatch):
    sent = []
    imports._sent.clear()
    monkeypatch.setattr(imports.charts, "_resolve", lambda entry: {"id": "abcdefghijk", "name": "A", "artists": []})
    monkeypatch.setattr(imports.catalog, "is_ready", lambda track_id: False)
    monkeypatch.setattr(imports, "send_process_request", lambda track: sent.append(track))
    first = imports.match_song(MatchRequest(title="A", process=True))
    second = imports.match_song(MatchRequest(title="A", process=True))
    assert first["processing"] and not second["processing"] and len(sent) == 1
    assert not imports.match_song(MatchRequest(title="A", process=False))["processing"]


def test_a_differently_titled_song_is_found_by_its_length(monkeypatch):
    track = {"id": "abcdefghijk", "name": "Paper Clouds", "artists": []}
    asked = []
    monkeypatch.setattr(imports.charts, "_resolve", lambda entry: None)
    monkeypatch.setattr(imports.charts, "resolve_by_length", lambda entry, seconds, cover=None, album=None, track_number=None: asked.append(seconds) or track)
    monkeypatch.setattr(imports.catalog, "is_ready", lambda track_id: True)
    assert imports.match_song(MatchRequest(title="剪雲者", artist="林俊傑", duration=241.5))["track"] == track
    assert asked == [241.5]
    # without a length there is nothing to go by
    asked.clear()
    assert imports.match_song(MatchRequest(title="剪雲者", artist="林俊傑"))["track"] is None and not asked


COVER = "https://i.scdn.co/image/same"


def _length_pool(monkeypatch, tracks):
    from services import charts

    class Fake:
        def search(self, query, filter=None, limit=20):
            if filter == "artists":
                return [{"browseId": "CHANNEL"}]
            return tracks

    monkeypatch.setattr(charts.catalog, "_ytm", lambda: Fake())
    monkeypatch.setattr(charts.catalog, "_playable", lambda t: True)
    monkeypatch.setattr(charts.catalog, "_cached", lambda key, ttl, fn: fn())
    monkeypatch.setattr(charts.catalog, "to_track", lambda hit, kind: hit)
    monkeypatch.setattr(charts, "same_cover", lambda url, track: url == "https://i.scdn.co/image/same")
    return charts


def _hit(id, name, seconds, artist="JJ Lin"):
    return {"id": id, "name": name, "artists": [{"id": "CHANNEL" if artist == "JJ Lin" else artist, "name": artist}], "duration_ms": int(seconds * 1000)}


def test_length_match_takes_the_one_recording_that_fits(monkeypatch):
    charts = _length_pool(monkeypatch, [_hit("a" * 11, "Stay", 241), _hit("b" * 11, "Other", 200)])
    assert charts.resolve_by_length({"title": "穿越", "artist": "JJ Lin"}, 241.6, COVER)["name"] == "Stay"


def test_length_match_gives_up_when_unsure(monkeypatch):
    two = _length_pool(monkeypatch, [_hit("a" * 11, "A", 241), _hit("b" * 11, "B", 241.5)])
    assert two.resolve_by_length({"title": "x", "artist": "JJ Lin"}, 241, COVER) is None
    other = _length_pool(monkeypatch, [_hit("a" * 11, "Stay", 241, artist="Someone Else")])
    assert other.resolve_by_length({"title": "x", "artist": "JJ Lin"}, 241, COVER) is None
    far = _length_pool(monkeypatch, [_hit("a" * 11, "Stay", 250)])
    assert far.resolve_by_length({"title": "x", "artist": "JJ Lin"}, 241, COVER) is None
    live = _length_pool(monkeypatch, [_hit("a" * 11, "Stay (Live)", 241)])
    assert live.resolve_by_length({"title": "x", "artist": "JJ Lin"}, 241, COVER) is None


def test_length_match_knows_the_artist_by_channel_not_spelling(monkeypatch):
    charts = _length_pool(monkeypatch, [_hit("a" * 11, "Paper Clouds", 216)])
    assert charts.resolve_by_length({"title": "剪雲者", "artist": "林俊傑"}, 216.3, COVER)["name"] == "Paper Clouds"


def test_length_match_refuses_when_two_of_the_artists_songs_fit(monkeypatch):
    charts = _length_pool(monkeypatch, [_hit("a" * 11, "Paper Clouds", 216), _hit("b" * 11, "進階", 217)])
    assert charts.resolve_by_length({"title": "剪雲者", "artist": "林俊傑"}, 216.3, COVER) is None


def test_length_match_needs_the_same_cover(monkeypatch):
    charts = _length_pool(monkeypatch, [_hit("a" * 11, "Paper Clouds", 216)])
    entry = {"title": "剪雲者", "artist": "林俊傑"}
    assert charts.resolve_by_length(entry, 216, "https://i.scdn.co/image/other") is None
    assert charts.resolve_by_length(entry, 216, None) is None


def test_length_match_accepts_the_same_album_name_without_a_cover(monkeypatch):
    charts = _length_pool(monkeypatch, [{**_hit("a" * 11, "Paper Clouds", 216), "album": {"name": "Message In A Bottle"}}])
    entry = {"title": "剪雲者", "artist": "林俊傑"}
    assert charts.resolve_by_length(entry, 216, None, "message in a bottle")["name"] == "Paper Clouds"
    assert charts.resolve_by_length(entry, 216, None, "瓶中信") is None


def test_the_song_is_found_inside_the_albums_other_edition_by_number_and_length(monkeypatch):
    from services import charts

    album = {"title": "Message In A Bottle", "thumbnails": [], "audioPlaylistId": "OLAK",
             "tracks": [{"videoId": "a" * 11, "title": "Little Big Us", "duration_seconds": 278, "artists": [{"name": "JJ Lin", "id": "CHANNEL"}]},
                        {"videoId": "b" * 11, "title": "Stay", "duration_seconds": 278, "artists": [{"name": "JJ Lin", "id": "CHANNEL"}]}]}

    class Fake:
        def search(self, query, filter=None, limit=20):
            if filter == "artists":
                return [{"browseId": "CHANNEL"}]
            return [{"browseId": "MPRE", "title": "Message In A Bottle", "thumbnails": [], "artists": [{"id": "CHANNEL"}]}]

        def get_album(self, browse_id):
            return album

    monkeypatch.setattr(charts.catalog, "_ytm", lambda: Fake())
    monkeypatch.setattr(charts.catalog, "_playable", lambda t: True)
    monkeypatch.setattr(charts.catalog, "_cached", lambda key, ttl, fn: fn())
    entry = {"title": "穿越", "artist": "JJ Lin"}
    found = charts.resolve_by_length(entry, 277.7, None, "message in a bottle", 2)
    assert found["name"] == "Stay"
    # the same length twice in the album, and no number to tell them apart: no answer
    assert charts.resolve_by_length(entry, 277.7, None, "message in a bottle", None) is None
    assert charts.resolve_by_length(entry, 277.7, None, "message in a bottle", 1)["name"] == "Little Big Us"


def test_a_guest_may_import_only_inside_a_room_a_host_opened(monkeypatch):
    import asyncio

    class Jam:
        def __init__(self, redis): pass
        def is_hosted(self, room_id): return room_id == "open-room"

    monkeypatch.setattr(imports, "RedisJamInterface", Jam)
    monkeypatch.setattr(imports, "get_db", lambda: None)
    monkeypatch.setattr(imports.charts, "resolve_entries", lambda name, owner, entries: ({"id": "c"}, []))
    entries = [imports.ImportEntry(title="A")]
    refused = asyncio.run(imports.resolve(imports.ImportRequest(entries=entries), None))
    elsewhere = asyncio.run(imports.resolve(imports.ImportRequest(entries=entries, room_id="other"), None))
    allowed = asyncio.run(imports.resolve(imports.ImportRequest(entries=entries, room_id="open-room"), None))
    host = asyncio.run(imports.resolve(imports.ImportRequest(entries=entries), {"sub": "u"}))
    assert (refused.status_code, elsewhere.status_code, allowed.status_code, host.status_code) == (401, 401, 200, 200)


def test_length_match_uses_the_release_to_choose_between_songs_of_one_length(monkeypatch):
    charts = _length_pool(monkeypatch, [_hit("a" * 11, "no full frontal", 211), _hit("b" * 11, "colors", 212)])
    monkeypatch.setattr(charts, "same_cover", lambda url, track: track["name"] == "colors")
    assert charts.resolve_by_length({"title": "顏色", "artist": "JJ Lin"}, 212, COVER)["name"] == "colors"


def _no_map(monkeypatch):
    saved = []
    monkeypatch.setattr(imports.song_map, "lookup", lambda entries: [imports.song_map.UNKNOWN] * len(entries))
    monkeypatch.setattr(imports.song_map, "save", lambda results: saved.extend(results))
    monkeypatch.setattr(imports.catalog, "is_ready", lambda track_id: True)
    return saved


def test_a_recording_matched_before_is_found_by_its_isrc(monkeypatch):
    track = {"id": "abcdefghijk", "name": "colors", "artists": []}
    monkeypatch.setattr(imports.song_map, "lookup", lambda entries: [track])
    monkeypatch.setattr(imports.charts, "_resolve", lambda entry: (_ for _ in ()).throw(AssertionError("searched")))
    monkeypatch.setattr(imports.catalog, "is_ready", lambda track_id: True)
    result = imports.match_song(MatchRequest(title="顏色", artist="Gareth.T", isrc="hk-abc-23-00001"))
    assert result["track"] == track


def test_another_services_title_finds_the_song_and_the_match_is_kept(monkeypatch):
    saved = _no_map(monkeypatch)
    track = {"id": "abcdefghijk", "name": "colors", "artists": [{"id": "C", "name": "Gareth.T"}], "duration_ms": 212000}
    monkeypatch.setattr(imports.charts, "_artist_ids", lambda artist: {"C"})
    monkeypatch.setattr(imports.isrc, "others", lambda code: iter([{"titles": ["colors"], "artist": "Gareth.T", "seconds": 212}]))
    monkeypatch.setattr(imports.charts, "_resolve", lambda entry: track if entry["title"] == "colors" else None)
    result = imports.match_song(MatchRequest(title="顏色", artist="Gareth.T", isrc="HKABC2300001", duration=212.4))
    assert result["track"] == track
    assert saved and saved[0][0]["source"] == "isrc" and saved[0][0]["source_id"] == "HKABC2300001" and saved[0][1] == track


def test_a_bad_isrc_is_ignored(monkeypatch):
    _no_map(monkeypatch)
    monkeypatch.setattr(imports.charts, "_resolve", lambda entry: None)
    monkeypatch.setattr(imports.isrc, "others", lambda code: (_ for _ in ()).throw(AssertionError("asked")))
    assert imports.match_song(MatchRequest(title="x", isrc="not a code"))["track"] is None


def test_a_guess_is_not_kept_under_the_isrc(monkeypatch):
    saved = _no_map(monkeypatch)
    monkeypatch.setattr(imports.charts, "_artist_ids", lambda artist: {"C"})
    monkeypatch.setattr(imports.charts, "same_cover", lambda url, track: False)
    track = {"id": "abcdefghijk", "name": "Other Name", "artists": [{"id": "C", "name": "Gareth.T"}], "duration_ms": 212000}
    monkeypatch.setattr(imports.charts, "_resolve", lambda entry: track)
    # right artist and length, but nothing says it is the same song: returned, not remembered
    assert imports.match_song(MatchRequest(title="顏色", artist="Gareth.T", isrc="HKABC2300001", duration=212))["track"] == track
    assert not saved
    # the wrong length is not remembered either
    track["name"] = "顏色"
    assert imports.match_song(MatchRequest(title="顏色", artist="Gareth.T", isrc="HKABC2300001", duration=230))["track"] == track
    assert not saved


def test_a_kept_answer_of_the_wrong_length_is_not_trusted(monkeypatch):
    kept = {"id": "abcdefghijk", "name": "Live", "artists": [], "duration_ms": 300000}
    fresh = {"id": "bbbbbbbbbbb", "name": "colors", "artists": [], "duration_ms": 212000}
    monkeypatch.setattr(imports.song_map, "lookup", lambda entries: [kept])
    monkeypatch.setattr(imports.song_map, "save", lambda results: None)
    monkeypatch.setattr(imports.charts, "_resolve", lambda entry: fresh)
    monkeypatch.setattr(imports.catalog, "is_ready", lambda track_id: True)
    assert imports.match_song(MatchRequest(title="顏色", isrc="HKABC2300001", duration=212))["track"] == fresh


def test_the_next_service_is_asked_only_when_the_first_does_not_lead_to_the_song(monkeypatch):
    saved = _no_map(monkeypatch)
    track = {"id": "abcdefghijk", "name": "colors", "artists": [], "duration_ms": 212000}
    asked = []

    def others(code):
        asked.append("deezer")
        yield {"titles": ["顏色"], "artist": "", "seconds": 0}  # the same title: no news
        asked.append("musicbrainz")
        yield {"titles": ["colors"], "artist": "", "seconds": 0}
        asked.append("never")
        yield {"titles": ["x"], "artist": "", "seconds": 0}

    monkeypatch.setattr(imports.isrc, "others", others)
    monkeypatch.setattr(imports.charts, "_resolve", lambda entry: track if entry["title"] == "colors" else None)
    assert imports.match_song(MatchRequest(title="顏色", isrc="HKI492550203"))["track"] == track
    assert asked == ["deezer", "musicbrainz"]


def test_musicbrainz_answers_become_titles(monkeypatch):
    from services import isrc as codes
    monkeypatch.setattr(codes.catalog, "_cached", lambda key, ttl, fn: fn())
    monkeypatch.setattr(codes, "_mb_get", lambda code: {"recordings": [
        {"title": "顏色", "length": 211040, "artist-credit": [{"name": "Gareth.T"}]}, {"title": "顏色"}]})
    assert codes.musicbrainz("HKI492550203") == {"titles": ["顏色"], "artist": "Gareth.T", "seconds": 211.04}
    monkeypatch.setattr(codes, "_mb_get", lambda code: {"recordings": []})
    assert codes.musicbrainz("HKI492550203") is None


def test_lyrics_are_found_by_name_for_a_song_with_no_recording(monkeypatch):
    from routes import lyrics
    from services.lyrics_sources import LyricsResult
    lyrics._lookups.clear()
    calls = []
    monkeypatch.setattr(lyrics, "find_lyrics", lambda *args: calls.append(args) or LyricsResult("[00:01.00]one\n[00:03.50]two", "lrclib", "synced"))
    body = lyrics.LookupRequest(title="顏色", artist="Gareth.T, 某人", duration=211)
    answer = lyrics._lookup_lyrics(body)
    assert [(l["time"], l["text"]) for l in answer["lyrics"]] == [(1.0, "one"), (3.5, "two")] and answer["confidence"] == "synced"
    assert calls[0][:2] == ("顏色", ["Gareth.T", "某人"]) and calls[0][4] is None
    lyrics._lookup_lyrics(body)
    assert len(calls) == 1  # asked once
    monkeypatch.setattr(lyrics, "find_lyrics", lambda *args: None)
    assert lyrics._lookup_lyrics(lyrics.LookupRequest(title="none", artist="x"))["lyrics"] == []
