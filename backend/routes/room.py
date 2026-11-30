import redis
from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from auth import require_host
from config import AUTH_REQUIRED
from interfaces.queue import RedisQueueInterface
import services.rooms as rooms_service
from models.user import User
from interfaces.jam import RedisJamInterface
from managers.websocket import WebSocketManager
from managers.db import get_db
from models.jam import Room
from redis_keys import RedisKeys

router = APIRouter()
ws_manager = WebSocketManager()


@router.post("/create")
async def create_room(
    room: Room,
    host: dict = Depends(require_host),
    redis_interface: RedisJamInterface = Depends(
        lambda: RedisJamInterface(get_db())
    ),
):
    owner = redis_interface.redis.get(RedisKeys.room_host(room.id))
    if owner and owner != host["sub"]:
        raise HTTPException(status_code=403, detail="That room belongs to another host")
    redis_interface.create_or_update_jam_state(room.id, {**room.model_dump(), "is_on": True})
    redis_interface.mark_hosted(room.id, host["sub"])
    code = redis_interface.get_or_create_code(room.id)
    return {"message": f"Room {room.id} created successfully.", "code": code}


class Migration(BaseModel):
    source: str  # the device-made room id this host used before their room became their account id


@router.post("/migrate")
async def migrate_room(
    body: Migration,
    host: dict = Depends(require_host),
    redis_interface: RedisJamInterface = Depends(
        lambda: RedisJamInterface(get_db())
    ),
):
    """Bring the queue of this host's old device room into their account room."""
    if not AUTH_REQUIRED:  # without sign-in there are no accounts, and every host would be "local"
        return {"moved": False}
    account = host["sub"]
    moved = rooms_service.adopt(redis_interface.redis, body.source, account, account)
    if moved:
        tracks = RedisQueueInterface(redis_interface.redis).get_queue(account)
        await ws_manager.multicast(account, {"type": "queue", "data": {
            "action": "arranged", "room_id": account, "tracks": [t.model_dump() for t in tracks]}})
    return {"moved": moved}


@router.get("/code/{code}")
async def get_room_by_code(
    code: str,
    redis_interface: RedisJamInterface = Depends(
        lambda: RedisJamInterface(get_db())
    ),
):
    room_id = redis_interface.room_for_code(code)
    if not room_id or not redis_interface.jam_exists(room_id):
        raise HTTPException(status_code=404, detail="No room has that code")
    return {"room_id": room_id}


@router.post("/{room_id}/join")
async def join_room(
    room_id: str,
    user: User,
    redis_interface: RedisJamInterface = Depends(
        lambda: RedisJamInterface(get_db())
    ),
):
    if not redis_interface.jam_exists(room_id):
        if user.id == room_id:
            redis_interface.create_or_update_jam_state(
                room_id, {"id": room_id, "is_on": True}
            )
        else:
            raise HTTPException(
                status_code=404, detail=f"Room {room_id} not found"
            )

    await ws_manager.multicast(room_id, {
        "type": "jam",
        "action": "joined",
        "data": {"participant": user.model_dump()},
    })
    return {"message": f"User {user.name} joined room {room_id} successfully."}


@router.post("/{room_id}/leave")
async def leave_room(
    room_id: str,
    user: User,
    redis_interface: RedisJamInterface = Depends(
        lambda: RedisJamInterface(get_db())
    ),
):
    if not redis_interface.jam_exists(room_id):
        raise HTTPException(
            status_code=404, detail=f"Room {room_id} not found"
        )

    await ws_manager.multicast(room_id, {
        "type": "jam",
        "action": "left",
        "data": {"participant": user.model_dump()},
    })
    return {"message": f"User {user.name} left room {room_id} successfully."}


@router.get("/{room_id}")
async def get_room(
    room_id: str,
    redis_interface: RedisJamInterface = Depends(
        lambda: RedisJamInterface(get_db())
    ),
):
    jam_state = redis_interface.get_jam_state(room_id)
    participants = ws_manager.rooms.get(room_id, [])
    if not jam_state:
        return None

    seen = set()
    deduped = []
    for p, _ in participants:
        if p.id not in seen:
            deduped.append(p.model_dump())
            seen.add(p.id)
    return {
        **jam_state.model_dump(),
        "vocal_on": jam_state.guide_level >= 1,  # for clients that predate the single guide level
        "participants": deduped,
        "code": redis_interface.get_or_create_code(room_id) if jam_state.is_on else None,
    }
