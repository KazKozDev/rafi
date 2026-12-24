"""DashScope Qwen Omni Live. Each spoken turn needs an image after speech begins."""

from __future__ import annotations

import asyncio
import base64
import json
import time
from io import BytesIO
from urllib.parse import urlencode

from PIL import Image

from ..commands import model_space
from ..providers.base import ProviderError

from ..types import Frame
from .base import LiveEvent, voiced
from .realtime import RealtimeBackend

DEFAULT_BASE_URL = "https://dashscope-intl.aliyuncs.com/api-ws/v1"


SENTENCE_PAUSE_MS = 700
SILENT_TURN_RATE = 16_000  # one second of silence at this rate carries a frame
# Speech reaches the server before it says so. This much of the microphone is
# sent again after a silent turn; it is less than SENTENCE_PAUSE_MS, so it never
# holds words of a sentence that already ended.
REPLAY_S = 0.6
# The model hears names worse than the recognizer writes them, so it gets both.
HEARD = "[What the user just said, as speech recognition wrote it; the recording is above. Never say it back to them] {text}"
BROKEN_SESSION = "InternalError"
# The server reports speech up to half a second after it began. A sound that is
# still unreported after the longest wait is noise to the server.
QUIET_S = 0.3
SPEECH_REPORT_S = 0.9
# The server ends the session on a message over 262144 bytes, and a busy page
# makes a bigger picture than that. The rest of the message is the small margin.
MAX_IMAGE_CHARS = 262_144 - 1_024
JPEG_QUALITIES = (75, 60, 45, 30)
SHRINK = 0.75


def fitted(frame: Frame, limit: int = MAX_IMAGE_CHARS) -> str:
    """The frame as base64 JPEG no longer than `limit`: lower quality first,
    then a smaller picture, so text stays as sharp as the limit allows."""
    encoded = frame.b64()
    if len(encoded) <= limit:
        return encoded
    with Image.open(BytesIO(frame.jpeg)) as opened:
        image = opened.convert("RGB")
    while True:
        for quality in JPEG_QUALITIES:
            out = BytesIO()
            image.save(out, "JPEG", quality=quality)
            encoded = base64.b64encode(out.getvalue()).decode()
            if len(encoded) <= limit or max(image.size) == 1:
                return encoded
        image = image.resize((max(1, round(image.width * SHRINK)), max(1, round(image.height * SHRINK))))


class QwenOmniBackend(RealtimeBackend):
    frame_on_speech = True
    _speaking = False
    _last_frame = -1e9
    _voice_t = -1e9  # the microphone last carried a voice
    _heard = b""  # the newest microphone audio, 16 kHz
    _open_calls: frozenset[str] = frozenset()  # calls the server still waits for
    _reply_owed = False  # a result sent before the last one of its response wants a reply
    max_fps = 1.0
    audio_rate = 16_000
    vendor = "qwen"
    function_call_event = "response.function_call_arguments.done"
    screen_after_act = True
    half_duplex = True  # it takes its own voice from the loudspeaker for the user's
    planner = "dashscope:deepseek-v4.1-flash-1214"  # same company; the first build trained for computer use
    reviews = True  # stops early: ask it to compare the request with the screen

    def __init__(self, *args, base_url: str = DEFAULT_BASE_URL, voice: str | None = None, **kw):
        super().__init__(*args, base_url=base_url, **kw)
        self.voice = voice  # None: the model's default
        self.coordinate_space = model_space(self.model)
        # With a shorter pause it cuts a sentence at every comma and acts on the pieces.
        self.silence_ms = max(self.silence_ms, SENTENCE_PAUSE_MS)
        self._audio_lock = asyncio.Lock()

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
                if event.active:
                    self._open_calls = frozenset()  # speech makes the server drop them
                    self._reply_owed = False
            elif event.kind == "tool_call":
                self._open_calls = self._open_calls | {event.call_id}
            yield event
            if event.kind == "transcript_in" and event.final and event.text.strip():
                await self.send_text(HEARD.format(text=event.text.strip()))
            if event.kind == "error" and event.text.startswith(BROKEN_SESSION):
                yield LiveEvent("closed")  # it answers nothing more and hangs up ten seconds later
                return

    def session_update(self, system: str, tools) -> dict:
        session = {
            "modalities": ["text", "audio"] if self.speak else ["text"],
            "instructions": system,
            "input_audio_format": "pcm16",
            "turn_detection": self._vad(),
            "input_audio_transcription": {"model": "gummy-realtime-v1"},
        }
        if self.speak and self.voice:
            session["voice"] = self.voice
        if tools:
            session["tools"] = [
                {"type": "function", "name": t.name, "description": t.description, "parameters": t.parameters}
                for t in tools
            ]
        return {"type": "session.update", "session": session}

    async def send_audio(self, pcm: bytes, rate: int) -> None:
        from .base import resample_pcm16

        async with self._audio_lock:  # never in the middle of send_screen
            if voiced(pcm):
                self._voice_t = time.monotonic()
            heard = resample_pcm16(pcm, rate, self.audio_rate)
            self._heard = (self._heard + heard)[-2 * int(REPLAY_S * self.audio_rate) :]
            await self._append_audio(heard)

    async def _append_audio(self, pcm: bytes) -> None:
        """16 kHz audio, as the server takes it."""
        await self._send({"type": "input_audio_buffer.append", "audio": base64.b64encode(pcm).decode()})

    async def _wait_for_quiet(self) -> None:
        """Until the voice in the microphone, if any, has been reported or ended."""
        deadline = time.monotonic() + SPEECH_REPORT_S
        while not self._speaking and time.monotonic() - self._voice_t < QUIET_S and time.monotonic() < deadline:
            await asyncio.sleep(0.02)

    async def send_screen(self, frame: Frame) -> None:
        """Show the screen without speech. Qwen takes images only inside an
        audio turn, so one second of silence carries the frame, committed by
        hand with voice detection off. While the user speaks the frames
        already go with the speech. Speech the server has not reported yet
        would clash with this turn and end the session, so what it holds is
        dropped first and sent again after."""
        await self._wait_for_quiet()
        if self._speaking:
            return
        async with self._audio_lock:
            await self._turn_detection(None)
            try:
                await self._send({"type": "input_audio_buffer.clear"})
                await self._append_audio(bytes(2 * SILENT_TURN_RATE))
                await self._send({"type": "input_image_buffer.append", "image": await asyncio.to_thread(fitted, frame)})
                await self._send({"type": "input_audio_buffer.commit"})
            finally:
                await self._turn_detection(self._vad())
            if self._heard:
                await self._append_audio(self._heard)
        self.frames_sent += 1

    async def send_tool_result(
        self, call_id: str, name: str, result: dict, frame: Frame | None = None, respond: bool = True
    ) -> None:
        """The server forgets a call once the user speaks over it: then the
        outcome is told as a note, and the answer to that speech uses it."""
        await self._wait_for_quiet()
        if call_id in self._open_calls:
            self._open_calls = self._open_calls - {call_id}
            respond = respond or self._reply_owed
            self._reply_owed = respond and bool(self._open_calls)
            if self._open_calls:  # the last result brings the screen and asks for the next step
                await self._send(
                    {
                        "type": "conversation.item.create",
                        "item": {"type": "function_call_output", "call_id": call_id, "output": json.dumps(result)},
                    }
                )
                return
            await super().send_tool_result(call_id, name, result, frame, respond)
            return
        note = f"[Rafi note, not the user] Result of {name}: {json.dumps(result, ensure_ascii=False)}"
        await self._send(
            {
                "type": "conversation.item.create",
                "item": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": note}]},
            }
        )

    async def send_typed(self, text: str, frame: Frame | None) -> None:
        if frame is not None:
            await self.send_screen(frame)
        await self.send_text(text)

    def _vad(self) -> dict:
        return {"type": "server_vad", "silence_duration_ms": self.silence_ms, "create_response": False}

    async def _turn_detection(self, value: dict | None) -> None:
        voice = {"voice": self.voice} if self.speak and self.voice else {}  # or it may go back to its own
        await self._send({"type": "session.update", "session": {"turn_detection": value, **voice}})

    async def send_frame(self, frame: Frame) -> bool:
        now = time.monotonic()
        if not self._speaking or now - self._last_frame < 0.5:
            return False
        self._last_frame = now
        await self._send({"type": "input_image_buffer.append", "image": await asyncio.to_thread(fitted, frame)})
        self.frames_sent += 1
        return True


def create(model: str, config, *, kind: type[QwenOmniBackend] = QwenOmniBackend, **kw) -> QwenOmniBackend:
    # One Omni model, two names: the realtime websocket is addressed by the
    # `-realtime` id even when the spec named the chat id.
    if model == "qwen3.8-omni-flash":
        model = "qwen3.8-omni-flash-realtime"
    configured = config.base_url("dashscope") or ""
    # DashScope's default base_url is compatible-mode/v1 (HTTP chat completions);
    # realtime WebSocket lives on api-ws/v1 unless explicitly overridden.
    ws_base = DEFAULT_BASE_URL if (not configured or "compatible-mode" in configured) else configured
    return kind(
        model or "qwen3.8-omni-flash-realtime",
        api_key=config.api_key("dashscope"),
        base_url=ws_base,
        **kw,
    )
