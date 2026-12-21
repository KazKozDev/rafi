"""Full-duplex parallel LiveBackend over any OpenAI-compatible VLM.

Bridges continuous screen video (`send_frame`), continuous microphone PCM with
energy VAD + instant barge-in (`send_audio`), and streaming line-by-line action
execution (`provider.stream`) into `LiveAgent` on a single concurrent timeline:

    mic PCM ──> VAD + Early/Fast STT ──┐
                                       ├──> OpenAI-compatible VLM (SSE stream)
    screen frames (FrameRing <=4 fps) ─┘        │ line-by-line as tokens arrive
                                                v
                                       LiveEvent("tool_call") -> immediate click/type/draw
                                       (interrupted instantly on user speech / mouse move)

Works with DeepSeek V4.1 Flash (official DeepSeek API, Alibaba DashScope,
DeepInfra, Fireworks, Baseten, OpenRouter, custom OpenAI-compatible proxy, or
local Ollama/vLLM/MLX servers).
"""

from __future__ import annotations

import asyncio
import sys
import time
import uuid
from collections import deque
from typing import Any, AsyncIterator, Sequence

from .. import draw, instant
from ..audio.early import early_enabled
from ..audio.stt import STT, make_stt
from ..audio.utterance import clean_transcript, is_stop
from ..audio.vad import rms_dbfs
from ..commands import (
    GRID,
    NORM1000,
    PIXELS,
    Command,
    LineParser,
    Rejected,
    coordinate_space,
)
from ..config import Config
from ..providers import Provider, ProviderError, get_provider
from ..providers.base import Message
from ..types import Frame, ToolSpec
from .agent import ACT_LINE_LIMIT, REF
from .base import LiveEvent, Usage, resample_pcm16

IN_RATE = 16_000
VAD_WINDOW_MS = 30
MIN_SPEECH_MS = 180
MAX_UTTERANCE_S = 25.0
MAX_CONTINUATION_TURNS = 8
MAX_HISTORY_MESSAGES = 12
POST_ACTION_SETTLE_S = 0.22
MAX_FRAME_WAIT_S = 0.65

# Prefix-stable system prompt (identical across turns to maximize DeepSeek FP4
# prefix KV-cache hit rate and minimize TTFT).
_MOD_KEY = "ctrl" if sys.platform == "win32" else "cmd"


def build_live_system_prompt(grid: bool, language: str = "") -> str:
    """Build a compact, KV-cache-friendly system prompt for line-by-line streaming."""
    coords = (
        f"Coordinates use a 0-{GRID} normalized grid (0 0 top-left, {GRID} {GRID} bottom-right)."
        if grid
        else "Coordinates are integer screenshot pixels (0 0 top-left)."
    )
    lang_hint = f" User language hint: {language}. Keep command verbs in English." if language else ""
    return (
        "You are Rafi Live, an ultra-fast real-time desktop agent. "
        "You see the live screen and act immediately as each command line streams out.\n"
        f"{coords}{lang_hint}\n"
        "Output ONLY executable command lines, one per line, NO markdown fences, NO explanations.\n"
        "Commands:\n"
        '  click X Y                  | click @"target"\n'
        '  double X Y                 | double @"target"\n'
        "  move X Y                   | scroll X Y DX DY\n"
        "  drag X1 Y1 X2 Y2\n"
        f'  type "text"                | press {_MOD_KEY}+l  | press enter\n'
        '  open "AppName"             | quit "AppName" | wait 200\n'
        '  say "short reply"          (short status or answer to user)\n'
        '  circle X Y 30              | arrow X1 Y1 X2 Y2 | label X Y "hint" | clear\n'
        "  done                       (emit when the user's request is complete)\n"
        "Rules:\n"
        "- Emit a tight sequence of sure steps (e.g. click field, type text, press enter) in one turn.\n"
        "- Stop after actions that open a new page/dialog so you see the updated screen on the next turn.\n"
        "- If the user asks a question or wants guidance only, use say / draw lines and then done.\n"
        "- Emit `done` as the final line once the goal is achieved."
    )


class LiveLineParser(LineParser):
    """Preserve symbolic targets until LiveAgent can look them up on the current screen."""

    def _line(self, line: str):
        parts = line.strip().split(maxsplit=1)
        if len(parts) == 2 and parts[0] in {"click", "double", "move"} and REF.fullmatch(parts[1]):
            self.count += 1
            return [Command(parts[0], {}, line.strip(), index=self.count - 1)]
        return super()._line(line)


class OpenAICompatLiveBackend:
    """Full-duplex LiveBackend driven by any OpenAI-compatible streaming VLM."""

    max_fps: float = 2.0
    burst_fps: float = 4.0
    audio_rate: int = IN_RATE
    prefers_crops: bool = False
    full_duplex: bool = True
    direct_coordinates: bool = True

    def __init__(
        self,
        provider_spec: str,
        config: Config,
        *,
        provider: Provider | None = None,
        stt: STT | None = None,
        silence_ms: int = 300,
        max_tokens: int = 320,
        max_continuation_turns: int = MAX_CONTINUATION_TURNS,
        vad_min_db: float = -42.0,
        vad_margin_db: float = 12.0,
    ):
        self.provider_spec = provider_spec
        self.config = config
        self.provider: Provider = provider or get_provider(provider_spec, config)
        self.stt: STT = stt or make_stt(config.stt, config)
        self.model = getattr(self.provider, "model", provider_spec)
        self.name = f"compat-live:{provider_spec}"
        self.silence_ms = max(150, int(silence_ms or 300))
        self.max_tokens = max_tokens
        self.max_continuation_turns = max_continuation_turns
        self.vad_min_db = vad_min_db
        self.vad_margin_db = vad_margin_db

        # Audio / VAD state
        self._vad_rest = b""
        self._noise_db = -60.0
        self._speaking = False
        self._speech_samples = 0
        self._silent_samples = 0
        self._utterance = bytearray()
        self._early = early_enabled(config)
        self._early_navigation = False
        self._committed = None
        self._preview_frame = None
        self._preview = None
        self._preview_text = ""
        self._preview_intent = None
        self._preview_samples = 0
        self._guide = False
        self._extra = ""

        # Continuous video frame state
        self._latest_frame: Frame | None = None
        self._frame_seq = 0
        self._frame_event = asyncio.Event()
        self.frames_sent = 0
        self.last_send_at: float | None = None

        # Event queue consumed by LiveAgent._events()
        self._events_q: asyncio.Queue[LiveEvent] = asyncio.Queue()
        self._closed = False

        # Conversation history & turn orchestration
        self._system_prompt = ""
        self._use_grid = False
        self._history: deque[Message] = deque(maxlen=MAX_HISTORY_MESSAGES)
        self._turn_task: asyncio.Task[None] | None = None
        self._stt_tasks: set[asyncio.Task[None]] = set()

        # Track in-flight tool calls dispatched by the active turn
        self._pending_tools: dict[str, asyncio.Future[dict[str, Any]]] = {}
        self._active_call_ids: set[str] = set()

    @property
    def idle_s(self) -> float:
        if self.last_send_at is None:
            return 0.0
        return max(0.0, time.monotonic() - self.last_send_at)

    def configure_session(self, guide: bool, extra: str, *, early_navigation: bool = False) -> None:
        self._early_navigation = early_navigation and not guide
        self._guide = guide
        self._extra = extra

    async def connect(self, system: str, tools: Sequence[ToolSpec]) -> None:
        self._use_grid = coordinate_space(self.provider, self.config.coordinate_space) == NORM1000
        self._system_prompt = build_live_system_prompt(self._use_grid, getattr(self.config, "stt_language", ""))
        self._system_prompt += self._extra
        self._closed = False
        self.last_send_at = time.monotonic()

    async def send_frame(self, frame: Frame, note: str = "") -> bool:
        if self._closed:
            return False
        self._latest_frame = frame
        self._frame_seq += 1
        self.frames_sent += 1
        self.last_send_at = time.monotonic()
        self._frame_event.set()
        return True

    async def send_audio(self, pcm: bytes, rate: int) -> None:
        if self._closed or not pcm:
            return
        chunk = resample_pcm16(pcm, rate, IN_RATE)
        data = self._vad_rest + chunk
        win_bytes = max(2, int(IN_RATE * VAD_WINDOW_MS / 1000) * 2)
        whole = len(data) - (len(data) % win_bytes)
        self._vad_rest = data[whole:]
        max_bytes = int(MAX_UTTERANCE_S * IN_RATE * 2)

        for i in range(0, whole, win_bytes):
            window = data[i : i + win_bytes]
            db = rms_dbfs(window)
            is_voice = db > max(self.vad_min_db, self._noise_db + self.vad_margin_db)
            samples = len(window) // 2

            if is_voice:
                if not self._speaking:
                    for pending in self._stt_tasks:
                        pending.cancel()
                    self._committed = None
                    self._preview_frame = None
                    self._preview_text = ""
                    self._preview_intent = None
                    self._preview = None
                    self._preview_samples = 0
                    self._speaking = True
                    self._speech_samples = 0
                    self._silent_samples = 0
                    self._utterance.clear()
                    # Immediate barge-in: cancel running SSE stream & active actions.
                    self._interrupt_active_turn()
                    self._emit(LiveEvent("activity", active=True))
                self._speech_samples += samples
                self._silent_samples = 0
                if len(self._utterance) < max_bytes:
                    self._utterance.extend(window)
            else:
                if not self._speaking:
                    self._noise_db = 0.95 * self._noise_db + 0.05 * db
                else:
                    self._silent_samples += samples
                    if len(self._utterance) < max_bytes:
                        self._utterance.extend(window)
                    # An earlier prefix may still be decoding at the first quiet window.
                    # Retry during silence so the final pass overlaps the VAD delay.
                    if self._early and self._speech_samples >= IN_RATE * MIN_SPEECH_MS // 1000:
                        self._start_preview()
                    if self._silent_samples * 1000 >= self.silence_ms * IN_RATE:
                        self._finish_utterance()

            if (
                self._early
                and is_voice
                and self._speech_samples >= IN_RATE * 0.6
                and self._speech_samples - self._preview_samples >= IN_RATE * 0.3
            ):
                self._start_preview()

    def _start_preview(self) -> None:
        if self._preview and (not self._preview.done() or self._preview_samples == self._speech_samples):
            return
        self._preview_samples = self._speech_samples
        self._preview = asyncio.create_task(self._recognize(bytes(self._utterance), self._latest_frame))
        self._stt_tasks.add(self._preview)
        self._preview.add_done_callback(self._stt_tasks.discard)

    async def _recognize(self, pcm: bytes, frame: Frame | None) -> str:
        try:
            text = clean_transcript(await self.stt.transcribe(pcm, IN_RATE) or "")
        except Exception:
            text = ""
        if not self._speaking or asyncio.current_task() is not self._preview:
            return text
        previous = self._preview_intent
        previous_frame = self._preview_frame
        self._preview_frame = frame
        self._preview_text = text
        self._preview_intent = intent = self._navigation(text)
        if text:
            self._emit(LiveEvent("transcript_in", text=text, args={"snapshot": True}))
        if self._committed:
            if is_stop(text) or (intent and intent != self._committed):
                self._interrupt_active_turn()
            return text
        # Pair each growing PCM prefix with the screen at that instant. Never
        # speculate across a changed screen, a missing frame or a long STT lag.
        if (
            self._early_navigation
            and intent
            and intent == previous
            and frame is not None
            and frame is previous_frame
            and frame is self._latest_frame
            and self._speech_samples - self._preview_samples <= IN_RATE * 0.45
            # A partial transcript may still change the target of a forced quit.
            and (intent.kind == "open" or (intent.kind == "scroll" and not intent.pages and abs(intent.dy) <= 360))
        ):
            line = instant.plan(intent, frame.width, frame.height)[0]
            self._committed = intent
            self._turn_task = asyncio.create_task(self._quick_action(text, line))
        return text

    def _finish_utterance(self) -> None:
        self._speaking = False
        self._emit(LiveEvent("activity", active=False))
        preview = self._preview if self._preview_samples == self._speech_samples else None
        if self._preview and not preview:
            self._preview.cancel()
        voiced_ms = self._speech_samples * 1000 / IN_RATE
        audio_bytes = bytes(self._utterance)
        self._utterance.clear()
        self._speech_samples = 0
        self._silent_samples = 0
        if voiced_ms < MIN_SPEECH_MS or not audio_bytes:
            return
        task = asyncio.create_task(self._transcribe_and_dispatch(audio_bytes, preview))
        self._stt_tasks.add(task)
        task.add_done_callback(self._stt_tasks.discard)

    async def _transcribe_and_dispatch(self, pcm: bytes, preview=None) -> None:
        try:
            raw = (await preview if preview else "") or await self.stt.transcribe(pcm, IN_RATE)
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            self._emit(LiveEvent("error", text=f"STT failed: {exc}"[:200]))
            return
        text = clean_transcript(raw or "")
        if not text:
            return
        self._emit(LiveEvent("transcript_in", text=text, final=True))
        if is_stop(text):
            self._interrupt_active_turn()
            return
        frame = self._latest_frame
        intent = self._preview_intent if preview and self._preview_text == text else self._navigation(text)
        if self._committed:
            # A late correction must not replay the spoken prefix through the model.
            if intent != self._committed:
                self._interrupt_active_turn()
                self._emit(LiveEvent("transcript_out", text="Команда изменилась. Повторите уточнение."))
                self._emit(LiveEvent("turn_complete"))
            return
        if intent and frame:
            line = instant.plan(intent, frame.width, frame.height)[0]
            self._turn_task = asyncio.create_task(self._quick_action(text, line))
            return
        await self.send_text(text)

    def _navigation(self, text: str):
        """Recognize only exact, bounded navigation commands."""
        if self._guide or self._extra:
            return None
        request = text.casefold().rstrip(".!?")
        # Loopback Whisper sometimes repeats a short sentence on trailing silence.
        first, sep, second = request.partition(". ")
        if sep and first == second:
            request = first
        for prefix in ("пролистай ", "прокрути ", "листай "):
            if request.startswith(prefix):
                request = {"вниз": "scroll down", "вверх": "scroll up"}.get(request[len(prefix) :], request)
        # Open/quit any app by its spoken name (instant grammar, English and
        # Russian). The same parser handles repetitions in push-to-talk.
        intent = instant.match(text)
        if intent is not None and intent.kind in ("open", "quit"):
            return intent
        if request.startswith("scroll "):
            intent = instant.match(request)
            if intent and intent.kind == "scroll":
                return intent
        return None

    async def _quick_action(self, text: str, line: str) -> None:
        self._history.append(Message("user", text))
        _, future = self._act([line])
        try:
            result = await asyncio.wait_for(future, timeout=30)
            self._history.append(Message("assistant", line))
            self._history.append(Message("user", f"Result: {result.get('ok', False)}"))
            if result.get("ok") is not True:
                self._action_failed(line.startswith("quit "))
        except TimeoutError:
            self._emit(LiveEvent("error", text="Action timed out"))
            self._action_failed(line.startswith("quit "))
        self._emit(LiveEvent("turn_complete"))

    def _action_failed(self, quitting: bool) -> None:
        ru = getattr(self.config, "stt_language", "").lower().startswith("ru")
        if quitting:
            text = "Не удалось подтвердить закрытие приложения." if ru else "Could not verify that the app quit."
        else:
            text = "Не удалось подтвердить результат действия." if ru else "Could not verify the action."
        self._emit(LiveEvent("transcript_out", text=text, args={"line": True}))

    def _act(self, lines: list[str]):
        return self._tool("act", {"lines": lines})

    def _tool(self, name: str, args: dict):
        call_id = f"cl_{uuid.uuid4().hex[:10]}"
        fut = asyncio.get_running_loop().create_future()
        self._pending_tools[call_id] = fut
        self._active_call_ids.add(call_id)
        self._emit(LiveEvent("tool_call", call_id=call_id, name=name, args=args))
        return call_id, fut

    async def send_text(self, text: str) -> None:
        if self._closed or not text.strip():
            return
        self._interrupt_active_turn()
        self._turn_task = asyncio.create_task(self._run_goal(text.strip()))

    async def send_tool_result(self, call_id: str, name: str, result: dict) -> None:
        fut = self._pending_tools.pop(call_id, None)
        self._active_call_ids.discard(call_id)
        if fut is not None and not fut.done():
            fut.set_result(result)

    def _interrupt_active_turn(self) -> None:
        if self._active_call_ids:
            ids = sorted(self._active_call_ids)
            self._active_call_ids.clear()
            self._emit(LiveEvent("tool_cancel", args={"ids": ids}))
        for fut in list(self._pending_tools.values()):
            if not fut.done():
                fut.cancel()
        self._pending_tools.clear()
        if self._turn_task is not None and not self._turn_task.done():
            self._turn_task.cancel()
            self._emit(LiveEvent("interrupted"))

    def _emit(self, ev: LiveEvent) -> None:
        if not self._closed:
            self._events_q.put_nowait(ev)

    def _dispatch_chunk(self, commands, raw_lines, dispatched, replies) -> bool:
        """Batch adjacent actions without waiting for another network chunk."""
        batch = []

        def flush():
            if batch:
                dispatched.append(("\n".join(batch), *self._act(batch.copy())))
                batch.clear()

        for cmd in commands:
            if isinstance(cmd, Rejected) and not REF.search(cmd.raw):
                continue
            verb = cmd.verb if isinstance(cmd, Command) else "act"
            if verb not in draw.ALL_DRAW_VERBS and verb not in ("say", "done"):
                if not self._guide:
                    raw_lines.append(cmd.raw)
                    batch.append(cmd.raw)
                    if len(batch) == ACT_LINE_LIMIT:
                        flush()
                continue
            flush()
            raw_lines.append(cmd.raw)
            if verb == "done":
                return True
            if verb == "say":
                text = str(cmd.args.get("text", "")).strip()
                if not text:
                    continue
                # A streaming model may announce success in the same chunk as
                # an action. Keep its reply until the client reports the outcome.
                if dispatched:
                    replies.append((cmd.raw, text))
                    continue
                self._emit(LiveEvent("transcript_out", text=text, args={"line": True}))
                call = self._tool("say", {"text": text})
            else:
                call = self._tool("draw", {"lines": [cmd.raw]})
            dispatched.append((cmd.raw, *call))
        flush()
        return False

    async def _wait_for_fresh_frame(self, after_seq: int, timeout: float) -> Frame | None:
        if self._frame_seq > after_seq and self._latest_frame is not None:
            return self._latest_frame
        self._frame_event.clear()
        try:
            async with asyncio.timeout(timeout):
                while self._frame_seq <= after_seq:
                    await self._frame_event.wait()
                    self._frame_event.clear()
        except TimeoutError:
            pass
        return self._latest_frame

    async def _run_goal(self, goal: str) -> None:
        """Stream actions line-by-line across turns until `done` or interrupted."""
        try:
            self._history.append(Message("user", goal))
            for turn_idx in range(self.max_continuation_turns):
                frame = self._latest_frame
                if frame is None:
                    frame = await self._wait_for_fresh_frame(0, 1.5)
                if frame is None:
                    self._emit(LiveEvent("error", text="no screen frame available"))
                    return

                messages = [Message("system", self._system_prompt), *list(self._history)]
                if turn_idx > 0:
                    messages.append(
                        Message("user", "Updated screen attached. Continue the task or emit `done` if complete.")
                    )

                space = NORM1000 if self._use_grid else PIXELS
                parser = LiveLineParser(width=frame.width, height=frame.height, space=space)

                dispatched: list[tuple[str, str, asyncio.Future[dict[str, Any]]]] = []
                raw_lines: list[str] = []
                replies: list[tuple[str, str]] = []
                saw_done = False
                seq_before_act = self._frame_seq

                self.last_send_at = time.monotonic()
                async for chunk in self.provider.stream(
                    messages,
                    images=[frame],
                    max_tokens=self.max_tokens,
                ):
                    if not saw_done:
                        saw_done = self._dispatch_chunk(parser.feed(chunk), raw_lines, dispatched, replies)

                if not saw_done:
                    saw_done = self._dispatch_chunk(parser.flush(), raw_lines, dispatched, replies)

                timing = getattr(self.provider, "timing", None)
                if timing and (timing.input_tokens or timing.output_tokens):
                    self._emit(
                        LiveEvent(
                            "usage",
                            usage=Usage(
                                in_text=int(timing.input_tokens or 0),
                                out_text=int(timing.output_tokens or 0),
                            ),
                        )
                    )

                # Wait for all streamed actions of this turn to report outcomes.
                outcomes: list[str] = []
                any_failed = False
                for line_raw, _cid, fut in dispatched:
                    try:
                        out = await asyncio.wait_for(fut, timeout=15.0)
                    except TimeoutError:
                        outcomes.append(f"{line_raw} -> timeout")
                        any_failed = True
                        continue
                    ok = out.get("ok") is True
                    if not ok:
                        any_failed = True
                        outcomes.append(f"{line_raw} -> error: {out.get('error', 'failed')}")
                    else:
                        outcomes.append(f"{line_raw} -> ok")

                if any_failed:
                    for raw, _ in replies:
                        raw_lines.remove(raw)
                    quitting = any(line.lower().startswith(("quit ", "close ")) for line in raw_lines)
                    if quitting or saw_done or any("_unverified" in item or " -> timeout" in item for item in outcomes):
                        self._action_failed(quitting)
                        saw_done = True
                else:
                    for _, text in replies:
                        self._emit(LiveEvent("transcript_out", text=text, args={"line": True}))
                        _, future = self._tool("say", {"text": text})
                        await asyncio.wait_for(future, timeout=15.0)

                if raw_lines:
                    self._history.append(Message("assistant", "\n".join(raw_lines)))
                if outcomes:
                    self._history.append(Message("user", "Results:\n" + "\n".join(outcomes)))

                if saw_done or (not dispatched and not any_failed):
                    self._emit(LiveEvent("turn_complete"))
                    return

                # Brief settle to pick up the post-action frame from continuous capture.
                await asyncio.sleep(POST_ACTION_SETTLE_S)
                await self._wait_for_fresh_frame(seq_before_act, MAX_FRAME_WAIT_S)

            self._emit(LiveEvent("turn_complete"))
        except asyncio.CancelledError:
            raise
        except ProviderError as exc:
            self._emit(LiveEvent("error", text=str(exc)[:200]))
            self._emit(LiveEvent("turn_complete"))
        except Exception as exc:
            self._emit(LiveEvent("error", text=f"{type(exc).__name__}: {exc}"[:200]))
            self._emit(LiveEvent("turn_complete"))

    async def events(self) -> AsyncIterator[LiveEvent]:
        while True:
            ev = await self._events_q.get()
            yield ev
            if ev.kind == "closed":
                return

    async def close(self) -> None:
        self._closed = True
        self._interrupt_active_turn()
        for t in list(self._stt_tasks):
            t.cancel()
        if self._stt_tasks:
            await asyncio.gather(*self._stt_tasks, return_exceptions=True)
        if self._turn_task is not None:
            await asyncio.gather(self._turn_task, return_exceptions=True)
        self._events_q.put_nowait(LiveEvent("closed"))


def create(model: str, config: Config, **kw: Any) -> OpenAICompatLiveBackend:
    """Create an OpenAICompatLiveBackend from a `compat-live:<vendor>:<model>`
    or `<vendor>-live:<model>` spec."""
    vendor_prefix = kw.pop("vendor_prefix", "")
    spec = f"{vendor_prefix}:{model}" if vendor_prefix else model
    if ":" not in spec:
        spec = f"openai-compatible:{spec}"
    silence_ms = kw.get("silence_ms", getattr(config, "live_silence_ms", 300))
    return OpenAICompatLiveBackend(spec, config, silence_ms=silence_ms)
