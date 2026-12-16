"""A remote shows a screen on the TV: relayed to the others, remembered for a TV that opens later."""
import asyncio

from managers.websocket import WebSocketManager


class Socket:
    def __init__(self):
        self.sent = []
        self.client_state = None

    async def send_json(self, data):
        self.sent.append(data)


def _manager():
    manager = WebSocketManager.__new__(WebSocketManager)
    manager._send_lock = asyncio.Lock()
    manager.screens = {}
    return manager


def test_a_screen_reaches_the_others_and_is_remembered(monkeypatch):
    async def run():
        manager = _manager()
        remote, tv = Socket(), Socket()
        monkeypatch.setattr("managers.websocket.WebSocketState", type("S", (), {"DISCONNECTED": object()}), raising=False)
        manager.rooms = {"r": [(object(), remote), (object(), tv)]}
        message = {"type": "jam", "action": "screen", "roomId": "r",
                   "data": {"screen": {"kind": "collection", "id": "chart:kkbox:297", "name": "Mandarin"}}}
        await manager.handle_screen_message(remote, "r", message)
        assert tv.sent == [message] and remote.sent == []
        assert manager.screens["r"] == message
        await manager.handle_screen_message(remote, "r", {**message, "data": {"screen": {"kind": "home"}}})
        assert "r" not in manager.screens  # the TV is back at its own start

    asyncio.run(run())


def test_a_screen_that_is_not_one_is_ignored():
    async def run():
        manager = _manager()
        manager.rooms = {"r": []}
        await manager.handle_screen_message(Socket(), "r", {"data": {"screen": {"kind": "elsewhere"}}})
        await manager.handle_screen_message(Socket(), "r", {"data": {}})
        assert manager.screens == {}

    asyncio.run(run())


def test_a_remote_key_reaches_the_others_and_nothing_else_does():
    async def run():
        manager = _manager()
        remote, tv = Socket(), Socket()
        manager.rooms = {"r": [(object(), remote), (object(), tv)]}
        key = {"type": "jam", "action": "key", "roomId": "r", "data": {"key": "left"}}
        await manager.handle_key_message(remote, "r", key)
        assert tv.sent == [key] and remote.sent == []
        await manager.handle_key_message(remote, "r", {**key, "data": {"key": "explode"}})
        await manager.handle_key_message(remote, "r", {**key, "data": {}})
        assert tv.sent == [key]

    asyncio.run(run())
