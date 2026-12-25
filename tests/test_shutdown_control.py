"""Brain shutdown never waits for a control request in flight, and a
brain that is told to quit leaves no socket file behind.

An MCP control request that waits on the app (an `observe` before the first
frame) kept running when the brain was cancelled: closing the control server
waits for open connections on Python 3.12, so the shutdown stalled for
seconds before the app sessions closed. On 3.11 the request was left running
on its own. serve() now cancels control requests before the control server
closes.

Offline: the real serve() on a temporary control path and a WebSocket port
on loopback, with a stand-in session whose call never returns. No app,
model, capture or input.
"""

import asyncio
import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

import pytest

import rafi.server as server
from rafi.config import Config

from ws_test_server import socket_dir

BRAIN = """
import asyncio
from rafi.config import Config
from rafi.server import serve
asyncio.run(serve("127.0.0.1", 0, Config(provider="fake", decider="fake")))
"""


class HangingSession:
    """An app session whose control call waits forever, like observe with no frame."""

    def __init__(self):
        self.started = asyncio.Event()
        self.cancelled = False

    async def call(self, **_):
        self.started.set()
        try:
            await asyncio.Event().wait()
        except asyncio.CancelledError:
            self.cancelled = True
            raise

    async def close(self):
        pass


async def open_control(path: Path):
    if sys.platform == "win32":
        info = json.loads(path.read_text())
        reader, writer = await asyncio.open_connection("127.0.0.1", info["port"])
        return reader, writer, {"token": info["token"]}
    reader, writer = await asyncio.open_unix_connection(str(path))
    return reader, writer, {}


def test_cancelling_the_brain_cancels_a_control_request_in_flight(monkeypatch):
    async def run():
        with socket_dir() as tmp:
            path = Path(tmp) / ("control.json" if sys.platform == "win32" else "control.sock")
            monkeypatch.setattr(server, "socket_path", lambda port: path)
            monkeypatch.setattr(server, "take_owner_token", lambda: None)
            hubs = []

            class RecordingHub(server.Hub):
                def __init__(self, *a, **kw):
                    super().__init__(*a, **kw)
                    hubs.append(self)

            monkeypatch.setattr(server, "Hub", RecordingHub)
            brain = asyncio.create_task(server.serve("127.0.0.1", 0, Config(provider="fake", decider="fake")))
            async with asyncio.timeout(5):
                while not path.exists():
                    await asyncio.sleep(0.01)
            session = HangingSession()
            hubs[0].sessions.add(session)
            reader, writer, auth = await open_control(path)
            writer.write(json.dumps({"op": "observe", **auth}).encode() + b"\n")
            await writer.drain()
            async with asyncio.timeout(5):
                await session.started.wait()

            t0 = time.monotonic()
            brain.cancel()
            with pytest.raises(asyncio.CancelledError):
                await asyncio.wait_for(brain, 3)
            assert time.monotonic() - t0 < 2, "the shutdown waited for the control request"
            assert session.cancelled, "the control request was cancelled, not left running"
            assert not hubs[0]._control_tasks
            # The client sees the connection end, with no answer.
            async with asyncio.timeout(2):
                assert await reader.read() == b""
            writer.close()

    asyncio.run(run())


def test_cancel_control_with_nothing_in_flight_returns_at_once():
    async def run():
        hub = server.Hub(Config(provider="fake", decider="fake"))
        async with asyncio.timeout(1):
            await hub.cancel_control()

    asyncio.run(run())


@pytest.mark.skipif(sys.platform == "win32", reason="Windows has no socket file and no SIGTERM")
def test_a_brain_told_to_quit_removes_its_socket():
    with socket_dir() as home:
        env = {**os.environ, "HOME": str(home)}
        command = [sys.executable, "-c", BRAIN]
        brain = subprocess.Popen(command, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            path = Path(home) / ".rafi" / "control-0.sock"
            deadline = time.monotonic() + 10
            while not path.exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            assert path.exists()
            brain.terminate()
            assert brain.wait(5) == -signal.SIGTERM  # it still ends as before
            assert not path.exists()
        finally:
            brain.kill()
            brain.wait()
