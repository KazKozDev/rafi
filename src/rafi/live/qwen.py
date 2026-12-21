"""DashScope Qwen Omni Live. Each spoken turn needs an image after speech begins."""

from __future__ import annotations

import asyncio
import base64
import json
import time
from urllib.parse import urlencode

from ..providers.base import ProviderError

from ..types import Frame
from .openai import OpenAIRealtimeBackend

DEFAULT_BASE_URL = "https://dashscope-intl.aliyuncs.com/api-ws/v1"


class QwenOmniBackend(OpenAIRealtimeBackend):
    frame_on_speech = True
    _speaking = False
    _last_frame = -1e9
    max_fps = 1.0
    audio_rate = 16_000
    prefers_crops = False
    vendor = "qwen"
    function_call_event = "response.function_call_arguments.done"

    def url(self) -> str:
        return self.base_url.replace("https://", "wss://", 1) + "/realtime?" + urlencode({"model": self.model})

    async def _configure(self, system, tools):
        async def expect(kind):
            event = json.loads(await self._ws.recv())
            if event.get("type") != kind:
                code = (event.get("error") or {}).get("code", "unexpected event")
                raise ProviderError(f"Qwen Omni: {code} while waiting for {kind}")

        async with asyncio.timeout(12):
            await expect("session.created")
            await super()._configure(system, tools)
            await expect("session.updated")

    async def events(self):
        async for event in super().events():
            if event.kind == "activity":
                self._speaking = event.active
            yield event

    def session_update(self, system: str, tools) -> dict:
        session = {
            "modalities": ["text", "audio"] if self.speak else ["text"],
            "instructions": system,
            "input_audio_format": "pcm16",
            "turn_detection": {"type": "server_vad", "silence_duration_ms": self.silence_ms},
            "input_audio_transcription": {"model": "gummy-realtime-v1"},
        }
        if tools:
            session["tools"] = [
                {"type": "function", "name": t.name, "description": t.description, "parameters": t.parameters}
                for t in tools
            ]
        return {"type": "session.update", "session": session}

    async def send_audio(self, pcm: bytes, rate: int) -> None:
        from .base import resample_pcm16

        await self._send(
            {"type": "input_audio_buffer.append", "audio": base64.b64encode(resample_pcm16(pcm, rate, 16000)).decode()}
        )

    async def send_frame(self, frame: Frame, note: str = "") -> bool:
        now = time.monotonic()
        if not self._speaking or now - self._last_frame < 0.5:
            return False
        self._last_frame = now
        await self._send({"type": "input_image_buffer.append", "image": frame.b64()})
        self.frames_sent += 1
        return True


def create(model: str, config, **kw) -> QwenOmniBackend:
    # One Omni model, two names: the realtime websocket is addressed by the
    # `-realtime` id even when the spec named the chat id.
    if model == "qwen3.8-omni-flash":
        model = "qwen3.8-omni-flash-realtime"
    configured = config.base_url("dashscope") or ""
    # DashScope's default base_url is compatible-mode/v1 (HTTP chat completions);
    # realtime WebSocket lives on api-ws/v1 unless explicitly overridden.
    ws_base = DEFAULT_BASE_URL if (not configured or "compatible-mode" in configured) else configured
    return QwenOmniBackend(
        model or "qwen3.8-omni-flash-realtime",
        api_key=config.api_key("dashscope"),
        base_url=ws_base,
        **kw,
    )
