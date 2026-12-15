"""Uploaded profile pictures: kept per account, only JPEGs, open to fetch."""
import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from routes import avatar as route
from test_device_auth import bearer, person_token
from test_device_auth import redis  # noqa: F401  (the fixture)

JPEG = b"\xff\xd8\xff\xe0" + b"picture" * 20 + b"\xff\xd9"


@pytest.fixture
def client(redis, monkeypatch):
    monkeypatch.setattr(route, "get_redis", lambda: redis)  # the shared fixture only patches the pairing route
    app = FastAPI()
    app.include_router(route.router, prefix="/avatars")
    return TestClient(app)


def name_of(response):
    return response.json()["path"].rsplit("/", 1)[1]


def test_an_upload_can_be_fetched_by_anyone(client):
    sent = client.post("/avatars", content=JPEG, headers=bearer(person_token("a")))
    assert sent.status_code == 200 and sent.json()["path"].startswith("/avatars/")
    got = client.get(sent.json()["path"])
    assert got.status_code == 200 and got.content == JPEG
    assert got.headers["content-type"] == "image/jpeg" and "immutable" in got.headers["cache-control"]
    assert got.headers["x-content-type-options"] == "nosniff"


def test_signing_in_is_required_to_upload(client):
    assert client.post("/avatars", content=JPEG).status_code == 401


def test_only_jpegs_of_a_sensible_size_are_kept(client):
    headers = bearer(person_token("a"))
    assert client.post("/avatars", content=b"<svg onload=alert(1)>", headers=headers).status_code == 415
    assert client.post("/avatars", content=b"\xff\xd8\xff" + b"x" * (route.MAX_BYTES + 1) + b"\xff\xd9",
                       headers=headers).status_code == 413


def test_a_new_picture_replaces_the_old_one(client):
    headers = bearer(person_token("a"))
    first = name_of(client.post("/avatars", content=JPEG, headers=headers))
    second = name_of(client.post("/avatars", content=JPEG + b"\xff\xd9", headers=headers))
    assert first != second
    assert client.get(f"/avatars/{first}").status_code == 404
    assert client.get(f"/avatars/{second}").status_code == 200


def test_two_accounts_never_share_a_picture(client):
    a = name_of(client.post("/avatars", content=JPEG, headers=bearer(person_token("a"))))
    b = name_of(client.post("/avatars", content=JPEG, headers=bearer(person_token("b"))))
    assert a != b
    client.delete("/avatars", headers=bearer(person_token("a")))
    assert client.get(f"/avatars/{a}").status_code == 404
    assert client.get(f"/avatars/{b}").status_code == 200


def test_only_real_names_are_looked_up(client):
    assert client.get("/avatars/..%2Fsecret.jpg").status_code == 404
    assert client.get("/avatars/nothing.jpg").status_code == 404


def test_uploads_are_rate_limited(client):
    headers = bearer(person_token("a"))
    codes = [client.post("/avatars", content=JPEG, headers=headers).status_code for _ in range(route.UPLOADS_PER_HOUR + 1)]
    assert codes[-1] == 429 and set(codes[:-1]) == {200}
