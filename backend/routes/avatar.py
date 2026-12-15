"""Profile pictures people upload.

The app shrinks the picture to a small square JPEG before sending it, so this only has to keep it, say no to anything
else, and serve it. A picture is stored under a hash of the account and its bytes, so its address changes whenever the
picture does (and caches can keep it forever), and an account keeps one: a new upload replaces the old one.

The stored value is base64, because the Redis client here decodes everything it reads as text.
"""
import base64
import hashlib
import re

from fastapi import APIRouter, Depends, HTTPException, Request, Response

from auth import require_host
from managers.db import get_redis

router = APIRouter()

MAX_BYTES = 64 * 1024
UPLOADS_PER_HOUR = 20
_NAME = re.compile(r"^[0-9a-f]{32}\.jpg$")
_IMAGE = "avatar:img:{h}"
_OWN = "avatar:own:{sub}"
_RATE = "avatar:rate:{sub}"


def _is_jpeg(data: bytes) -> bool:
    return len(data) > 4 and data[:3] == b"\xff\xd8\xff" and data[-2:] == b"\xff\xd9"


async def _body(request: Request) -> bytes:
    declared = request.headers.get("content-length")
    if declared and declared.isdigit() and int(declared) > MAX_BYTES:
        raise HTTPException(413, "That picture is too large")
    data = bytearray()
    async for chunk in request.stream():
        data += chunk
        if len(data) > MAX_BYTES:
            raise HTTPException(413, "That picture is too large")
    return bytes(data)


@router.post("")
async def upload(request: Request, host: dict = Depends(require_host)):
    """Keeps the picture as this account's own. Answers with where it can be fetched, relative to the API."""
    sub = host["sub"]
    redis = get_redis()
    key = _RATE.format(sub=sub)
    count = redis.incr(key)
    if count == 1:
        redis.expire(key, 3600)
    if count > UPLOADS_PER_HOUR:
        raise HTTPException(429, "Too many pictures. Try again later.")
    data = await _body(request)
    if not _is_jpeg(data):
        raise HTTPException(415, "Send the picture as a JPEG")
    name = hashlib.sha256(sub.encode() + b"\0" + data).hexdigest()[:32]
    redis.set(_IMAGE.format(h=name), base64.b64encode(data).decode())
    previous = redis.get(_OWN.format(sub=sub))
    redis.set(_OWN.format(sub=sub), name)
    if previous and previous != name:
        redis.delete(_IMAGE.format(h=previous))
    return {"path": f"/avatars/{name}.jpg"}


@router.delete("")
def remove(host: dict = Depends(require_host)):
    """The account goes back to a bundled picture: the uploaded one is deleted."""
    redis = get_redis()
    own = _OWN.format(sub=host["sub"])
    previous = redis.get(own)
    if previous:
        redis.delete(_IMAGE.format(h=previous), own)
    return {"ok": True}


@router.get("/{name}")
def fetch(name: str):
    """Open to everyone: other people in a room load each other's pictures."""
    if not _NAME.match(name):
        raise HTTPException(404, "No such picture")
    stored = get_redis().get(_IMAGE.format(h=name[:-4]))
    if not stored:
        raise HTTPException(404, "No such picture")
    return Response(
        base64.b64decode(stored),
        media_type="image/jpeg",
        headers={"Cache-Control": "public, max-age=31536000, immutable", "X-Content-Type-Options": "nosniff",
                 "Content-Security-Policy": "default-src 'none'"},
    )
