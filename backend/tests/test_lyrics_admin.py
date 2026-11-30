"""Editing lyrics and re-running the lyrics workers are admin-site features: the server enforces that, not just the page."""
import time

import jwt
import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

import auth
from routes import lyrics as lyrics_route

SECRET = "test-secret-test-secret-test-secret"
ADMIN_ONLY = [
    ("post", "/lyrics/VIDEO000001/update"),
    ("post", "/lyrics/VIDEO000001/refresh"),
    ("post", "/lyrics/VIDEO000001/candidates"),
    ("post", "/lyrics/VIDEO000001/align"),
]


def bearer(email):
    token = jwt.encode({"sub": email, "email": email, "aud": "authenticated", "exp": int(time.time()) + 60}, SECRET, algorithm="HS256")
    return {"Authorization": f"Bearer {token}"}


@pytest.fixture
def client(monkeypatch):
    monkeypatch.setattr(auth, "AUTH_REQUIRED", True)
    monkeypatch.setattr(auth, "SUPABASE_JWT_SECRET", SECRET)
    monkeypatch.setattr(auth, "ADMIN_EMAILS", {"boss@example.com"})
    monkeypatch.setattr(lyrics_route.library, "load_track", lambda track_id: None)  # an unknown track: the handler answers 404
    app = FastAPI()
    app.include_router(lyrics_route.router, prefix="/lyrics")
    return TestClient(app)


@pytest.mark.parametrize("method,path", ADMIN_ONLY)
def test_a_guest_is_asked_to_sign_in(client, method, path):
    assert getattr(client, method)(path, json={}).status_code == 401


@pytest.mark.parametrize("method,path", ADMIN_ONLY)
def test_a_signed_in_user_who_is_not_an_admin_is_refused(client, method, path):
    assert getattr(client, method)(path, json={}, headers=bearer("friend@example.com")).status_code == 403


@pytest.mark.parametrize("method,path", ADMIN_ONLY)
def test_an_admin_gets_through_to_the_handler(client, method, path):
    # past sign-in and the admin check: an empty body is then rejected as invalid, an unknown track as not found
    assert getattr(client, method)(path, json={}, headers=bearer("boss@example.com")).status_code in (404, 422)


def test_the_delay_slider_stays_open_to_guests_in_a_jam(client, monkeypatch):
    async def noop(*_a, **_k):
        pass
    stored = []
    monkeypatch.setattr(lyrics_route.ws_manager, "broadcast", noop)
    monkeypatch.setattr(lyrics_route, "get_db", lambda: object())
    monkeypatch.setattr(lyrics_route, "RedisQueueInterface", lambda r: type("Q", (), {"store_track_delay": lambda self, i, d: stored.append((i, d))})())
    assert client.post("/lyrics/delay", json={"id": "VIDEO000001", "delay": 0.5}).status_code == 200
    assert stored == [("VIDEO000001", 0.5)]
