"""A rotating proxy must keep one IP for a whole fetch: {session} is a fresh id per call, the same within it."""
import pytest
import yt_dlp

from services import downloader


@pytest.fixture(autouse=True)
def _no_primary_unless_a_test_sets_one(monkeypatch):
    monkeypatch.setattr(downloader, "YTDLP_PROXY_PRIMARY", "")
    monkeypatch.setattr(downloader, "_primary_checked", (float("-inf"), False))


def test_session_placeholder_is_replaced_with_a_fresh_id(monkeypatch):
    monkeypatch.setattr(downloader, "YTDLP_PROXY", "http://login__sessid.{session}:pw@gw.example:823")
    monkeypatch.setattr(downloader, "YTDLP_COOKIES_FILE", "")
    a = downloader._network_opts()["proxy"]
    b = downloader._network_opts()["proxy"]
    assert "{session}" not in a and a.startswith("http://login__sessid.") and a.endswith(":pw@gw.example:823")
    assert a != b


def test_plain_proxy_url_is_used_as_is(monkeypatch):
    monkeypatch.setattr(downloader, "YTDLP_PROXY", "http://login:pw@gw.example:823")
    monkeypatch.setattr(downloader, "YTDLP_COOKIES_FILE", "")
    assert downloader._network_opts() == {"proxy": "http://login:pw@gw.example:823"}


def test_no_proxy_means_no_option(monkeypatch):
    monkeypatch.setattr(downloader, "YTDLP_PROXY", "")
    monkeypatch.setattr(downloader, "YTDLP_COOKIES_FILE", "")
    assert downloader._network_opts() == {}


def test_download_retries_with_a_new_proxy_session(monkeypatch, tmp_path):
    import os
    import yt_dlp
    monkeypatch.setattr(downloader, "YTDLP_PROXY", "http://login__sessid.{session}:pw@gw.example:823")
    monkeypatch.setattr(downloader, "YTDLP_COOKIES_FILE", "")
    monkeypatch.setattr(downloader, "RAW_AUDIO_DIR", str(tmp_path))
    proxies = []

    class FakeYDL:
        def __init__(self, opts):
            proxies.append(opts["proxy"])

        def __enter__(self):
            return self

        def __exit__(self, *_):
            pass

        def download(self, _urls):
            if len(proxies) < 3:
                raise yt_dlp.utils.DownloadError("unable to download video data: HTTP Error 403: Forbidden")
            (tmp_path / "s.mp3").write_bytes(b"x")

    monkeypatch.setattr(downloader.yt_dlp, "YoutubeDL", FakeYDL)
    downloader._download("s", "song", "https://example.com/v")
    assert len(proxies) == 3 and len(set(proxies)) == 3  # a different IP each time
    assert os.path.exists(tmp_path / "s.mp3")


def test_download_gives_up_after_the_last_attempt(monkeypatch, tmp_path):
    import pytest
    import yt_dlp
    monkeypatch.setattr(downloader, "YTDLP_PROXY", "http://login:pw@gw.example:823")
    monkeypatch.setattr(downloader, "YTDLP_COOKIES_FILE", "")
    monkeypatch.setattr(downloader, "RAW_AUDIO_DIR", str(tmp_path))
    calls = []

    class FakeYDL:
        def __init__(self, opts):
            calls.append(1)

        def __enter__(self):
            return self

        def __exit__(self, *_):
            pass

        def download(self, _urls):
            raise yt_dlp.utils.DownloadError("HTTP Error 403: Forbidden")

    monkeypatch.setattr(downloader.yt_dlp, "YoutubeDL", FakeYDL)
    with pytest.raises(yt_dlp.utils.DownloadError):
        downloader._download("s", "song", "https://example.com/v")
    assert len(calls) == downloader.DOWNLOAD_ATTEMPTS


PI = "socks5h://100.1.2.3:1080"
GATEWAY = "http://login:pw@gw.example:823"


def _with_primary(monkeypatch, up):
    monkeypatch.setattr(downloader, "YTDLP_PROXY_PRIMARY", PI)
    monkeypatch.setattr(downloader, "YTDLP_PROXY", GATEWAY)
    monkeypatch.setattr(downloader, "YTDLP_COOKIES_FILE", "")
    monkeypatch.setattr(downloader, "_primary_up", lambda: up)


def test_the_primary_proxy_is_used_first(monkeypatch):
    _with_primary(monkeypatch, up=True)
    assert downloader._network_opts() == {"proxy": PI}


def test_an_unreachable_primary_falls_back(monkeypatch):
    _with_primary(monkeypatch, up=False)
    assert downloader._network_opts() == {"proxy": GATEWAY}


def test_reachability_is_a_connection_check_and_is_cached(monkeypatch):
    monkeypatch.setattr(downloader, "YTDLP_PROXY_PRIMARY", PI)
    calls = []

    def refuse(addr, timeout):
        calls.append(addr)
        raise ConnectionRefusedError

    monkeypatch.setattr(downloader.socket, "create_connection", refuse)
    assert downloader._primary_up() is False and downloader._primary_up() is False
    assert calls == [("100.1.2.3", 1080)]  # one check, the second answer came from the cache


def _fake_ydl(monkeypatch, tmp_path, fails_on):
    """A YoutubeDL that fails for the proxies in `fails_on`; returns the list of proxies it was built with."""
    monkeypatch.setattr(downloader, "RAW_AUDIO_DIR", str(tmp_path))
    proxies = []

    class FakeYDL:
        def __init__(self, opts):
            proxies.append(opts.get("proxy"))

        def __enter__(self):
            return self

        def __exit__(self, *_):
            pass

        def download(self, _urls):
            if proxies[-1] in fails_on:
                raise yt_dlp.utils.DownloadError("HTTP Error 403: Forbidden")
            (tmp_path / "s.mp3").write_bytes(b"x")

    monkeypatch.setattr(downloader.yt_dlp, "YoutubeDL", FakeYDL)
    return proxies


def test_a_download_failing_on_the_primary_continues_on_the_fallback(monkeypatch, tmp_path):
    _with_primary(monkeypatch, up=True)
    proxies = _fake_ydl(monkeypatch, tmp_path, fails_on={PI})
    downloader._download("s", "song", "https://example.com/v")
    assert proxies == [PI, GATEWAY]


def test_the_primary_failing_does_not_use_up_the_fallbacks_attempts(monkeypatch, tmp_path):
    _with_primary(monkeypatch, up=True)
    proxies = _fake_ydl(monkeypatch, tmp_path, fails_on={PI, GATEWAY})
    with pytest.raises(yt_dlp.utils.DownloadError):
        downloader._download("s", "song", "https://example.com/v")
    assert proxies == [PI] + [GATEWAY] * downloader.DOWNLOAD_ATTEMPTS


def test_a_download_with_the_primary_down_never_touches_it(monkeypatch, tmp_path):
    _with_primary(monkeypatch, up=False)
    proxies = _fake_ydl(monkeypatch, tmp_path, fails_on=set())
    downloader._download("s", "song", "https://example.com/v")
    assert proxies == [GATEWAY]


def test_a_search_failing_on_the_primary_retries_on_the_fallback(monkeypatch):
    _with_primary(monkeypatch, up=True)
    proxies = []

    class FakeYDL:
        def __init__(self, opts):
            proxies.append(opts.get("proxy"))

        def __enter__(self):
            return self

        def __exit__(self, *_):
            pass

        def extract_info(self, *_a, **_k):
            if proxies[-1] == PI:
                raise yt_dlp.utils.ExtractorError("blocked")
            return {"entries": [{"id": "abc", "title": "t", "duration": 200}]}

    monkeypatch.setattr(downloader.yt_dlp, "YoutubeDL", FakeYDL)
    assert downloader._search_youtube("q")[0]["id"] == "abc"
    assert proxies == [PI, GATEWAY]
