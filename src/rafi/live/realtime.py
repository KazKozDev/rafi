"""The realtime WebSocket protocol Qwen Omni speaks: connection, events, replies.

qwen.py adds what is its own: the session, the microphone and the screen."""

from __future__ import annotations

import asyncio
import base64
import json
import ssl
from typing import Any, AsyncIterator, Sequence
from urllib.parse import urlencode

import certifi
from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed

from ..config import ws_proxy
from ..providers.base import ProviderError
from ..types import Frame, ToolSpec
from .base import LiveEvent, Usage


def usage_from(u: dict[str, Any]) -> Usage:
    i = u.get("input_token_details") or {}
    o = u.get("output_token_details") or {}
    out = Usage(
        in_text=int(i.get("text_tokens") or 0),
        in_audio=int(i.get("audio_tokens") or 0),
        in_image=int(i.get("image_tokens") or 0),
        out_text=int(o.get("text_tokens") or 0),
        out_audio=int(o.get("audio_tokens") or 0),
    )
    if not i and u.get("input_tokens"):
        out.in_text = int(u["input_tokens"])
    if not o and u.get("output_tokens"):
        out.out_text = int(u["output_tokens"])
    return out


class RealtimeBackend:
    vendor = ""
    response_per_result = True  # every tool result starts a response of its own
    silent_results = True  # unless told not to (`respond`)
    function_call_event = "response.output_item.done"

    def __init__(
        self,
        model: str,
        *,
        api_key: str | None,
        base_url: str,
        silence_ms: int = 300,
        speak: bool = False,
    ):
        if not api_key:
            raise ProviderError(f"no {self.vendor} API key")
        self.model = model
        self.name = f"{self.vendor}-realtime:{model}"
        self._key = api_key
        self.base_url = base_url.rstrip("/")
        self.silence_ms = silence_ms
        self.speak = speak
        self._ws = None
        self._cm = None
        self._lock = asyncio.Lock()
        self.frames_sent = 0
        self.reconnects = 0

    def url(self) -> str:
        return self.base_url.replace("https://", "wss://", 1) + "/realtime?" + urlencode({"model": self.model})

    async def connect(self, system: str, tools: Sequence[ToolSpec]) -> None:
        url = self.url()
        self._cm = connect(
            url,
            ssl=ssl.create_default_context(cafile=certifi.where()),
            additional_headers={"Authorization": f"Bearer {self._key}"},
            max_size=16 << 20,
            proxy=ws_proxy(url),
        )
        self._ws = await self._cm.__aenter__()
        await self._configure(system, tools)

    async def _configure(self, system: str, tools: Sequence[ToolSpec]) -> None:
        await self._send(self.session_update(system, tools))

    async def _send(self, payload: dict) -> None:
        if self._ws is None:
            raise ProviderError("Realtime WebSocket is not connected")
        async with self._lock:
            await self._ws.send(json.dumps(payload))

    async def tell(self, text: str) -> None:
        """Something to know for later: no reply is asked for."""
        await self._send(
            {
                "type": "conversation.item.create",
                "item": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": text}]},
            }
        )

    async def ask_reply(self) -> None:
        await self._send({"type": "response.create"})

    async def send_text(self, text: str) -> None:
        await self.tell(text)
        await self.ask_reply()

    async def send_tool_result(
        self, call_id: str, name: str, result: dict, frame: Frame | None = None, respond: bool = True
    ) -> None:
        """`respond` False: the model learns the result and says nothing to it."""
        await self._send(
            {
                "type": "conversation.item.create",
                "item": {"type": "function_call_output", "call_id": call_id, "output": json.dumps(result)},
            }
        )
        if not respond:
            return
        if frame is not None:
            await self.send_screen(frame)
        await self._send({"type": "response.create"})

    async def events(self) -> AsyncIterator[LiveEvent]:
        while True:
            try:
                ev = json.loads(await self._ws.recv())
            except ConnectionClosed as exc:
                why = exc.rcvd.reason if exc.rcvd is not None else ""
                yield LiveEvent("error", text=f"closed ({exc.code}) {why}".strip()[:200])
                yield LiveEvent("closed")
                return
            kind = ev.get("type", "")
            if kind in (
                "response.output_text.delta",
                "response.output_audio_transcript.delta",
                "response.text.delta",
                "response.audio_transcript.delta",
            ):
                yield LiveEvent("transcript_out", text=ev.get("delta", ""))
            elif kind in ("response.output_audio.delta", "response.audio.delta"):
                yield LiveEvent("audio_out", audio=base64.b64decode(ev.get("delta", "")))
            elif kind == "conversation.item.input_audio_transcription.delta":
                yield LiveEvent("transcript_in", text=ev.get("delta", ""))
            elif kind == "conversation.item.input_audio_transcription.completed":
                yield LiveEvent("transcript_in", text=ev.get("transcript", ""), final=True)
            elif kind == "input_audio_buffer.speech_started":
                yield LiveEvent("activity", active=True)
            elif kind == "input_audio_buffer.speech_stopped":
                yield LiveEvent("activity", active=False)
            elif kind == self.function_call_event:
                if kind == "response.output_item.done":
                    # The argument stream can end even when the call is interrupted.
                    ev = ev.get("item") or {}
                    if ev.get("type") != "function_call" or ev.get("status") != "completed":
                        continue
                try:
                    args = json.loads(ev.get("arguments") or "{}")
                except ValueError:
                    args = {"_raw": ev.get("arguments")}
                yield LiveEvent("tool_call", call_id=ev.get("call_id", ""), name=ev.get("name", ""), args=args)
            elif kind == "response.done":
                resp = ev.get("response") or {}
                if resp.get("status") == "cancelled":
                    yield LiveEvent("interrupted")
                if resp.get("usage"):
                    yield LiveEvent("usage", usage=usage_from(resp["usage"]))
                yield LiveEvent("turn_complete")
            elif kind == "error":
                err = ev.get("error") or {}
                yield LiveEvent(
                    "error", text=": ".join(str(err[k]) for k in ("code", "message") if err.get(k)) or "error"
                )

    async def close(self) -> None:
        cm, self._cm, self._ws = self._cm, None, None
        if cm is not None:
            try:
                await cm.__aexit__(None, None, None)
            except Exception:
                pass
