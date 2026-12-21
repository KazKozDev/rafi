"""Tests for OpenAI-compatible providers (DashScope/Alibaba, DeepInfra, Fireworks,
Baseten), Cyrillic AX resolution, and full-duplex OpenAICompatLiveBackend."""

from __future__ import annotations

import asyncio
import struct
from typing import AsyncIterator, Sequence


from rafi.commands import NORM1000
from rafi.config import Config
from rafi.live import LiveEvent, make_backend, match_ax, uses_local_stt_pipeline
from rafi.live.openai_compat_live import OpenAICompatLiveBackend
from rafi.providers import get_provider
from rafi.providers.base import Frame, Message, StreamTiming, ToolSpec


class FakeStreamingProvider:
    vendor = "dashscope"
    model = "deepseek-v4.1-flash-1017"
    name = "dashscope:deepseek-v4.1-flash-1017"
    coordinate_space = NORM1000

    def __init__(self, turns: list[list[str]], *, delay_s: float = 0.0):
        self.turns = list(turns)
        self.delay_s = delay_s
        self.calls: list[list[Message]] = []
        self.timing = StreamTiming()

    async def stream(
        self,
        messages: list[Message],
        *,
        images: Sequence[Frame] = (),
        tools: Sequence[ToolSpec] = (),
        max_tokens: int = 800,
    ) -> AsyncIterator[str]:
        self.calls.append(list(messages))
        self.timing = StreamTiming()
        chunks = self.turns.pop(0) if self.turns else ["done\n"]
        for ch in chunks:
            if self.delay_s:
                await asyncio.sleep(self.delay_s)
            yield ch


class FakeSTT:
    name = "fake:stt"

    def __init__(self, replies: list[str]):
        self.replies = list(replies)
        self.calls = 0

    async def transcribe(self, pcm: bytes, rate: int) -> str:
        self.calls += 1
        return self.replies.pop(0) if self.replies else ""


def _tone_pcm(amplitude: int, ms: int, rate: int = 16_000) -> bytes:
    n = int(rate * ms / 1000)
    return struct.pack(f"<{n}h", *([amplitude] * n))


def test_openai_compatible_vendors_and_deepseek_flash_optimizations(monkeypatch):
    monkeypatch.setenv("DASHSCOPE_API_KEY", "test-dashscope")
    monkeypatch.setenv("DEEPINFRA_API_KEY", "test-deepinfra")
    monkeypatch.setenv("FIREWORKS_API_KEY", "test-fireworks")
    monkeypatch.setenv("BASETEN_API_KEY", "test-baseten")
    cfg = Config()

    dash = get_provider("dashscope:deepseek-v4.1-flash-1017", cfg)
    assert dash.coordinate_space == NORM1000
    assert "dashscope-intl.aliyuncs.com/compatible-mode/v1" in dash.base_url
    payload_dash = dash.payload([Message("user", "hi")], [], 200)
    assert payload_dash.get("enable_thinking") is False

    ali = get_provider("alibaba:deepseek-v4.1-flash-1017", cfg)
    assert ali.coordinate_space == NORM1000
    assert ali.payload([Message("user", "hi")], [], 200).get("enable_thinking") is False

    for spec in (
        "deepinfra:deepseek-ai/DeepSeek-V4.1-Flash",
        "fireworks:accounts/fireworks/models/deepseek-v4.1-flash",
        "baseten:deepseek-v4.1-flash",
    ):
        prov = get_provider(spec, cfg)
        assert prov.coordinate_space == NORM1000
        assert prov.payload([Message("user", "hi")], [], 200).get("thinking") == {"type": "disabled"}


def test_qwen_realtime_keeps_ws_url_when_dashscope_is_compatible_mode(monkeypatch):
    monkeypatch.setenv("DASHSCOPE_API_KEY", "test-dashscope")
    cfg = Config()
    backend = make_backend("qwen:qwen3.8-omni-flash-realtime", cfg)
    assert "api-ws/v1" in backend.url()
    assert "compatible-mode" not in backend.url()


def test_qwen_omni_chat_and_realtime_names_are_one_model(monkeypatch):
    from rafi.live import is_qwen_omni

    monkeypatch.setenv("DASHSCOPE_API_KEY", "test-dashscope")
    cfg = Config()
    for spec in (
        "qwen:qwen3.8-omni-flash",
        "qwen:qwen3.8-omni-flash-realtime",
        "qwen-omni:qwen3.8-omni-flash",
        "dashscope:qwen3.8-omni-flash-realtime",
    ):
        assert is_qwen_omni(spec), spec
        # The websocket is always addressed by the realtime id.
        assert "model=qwen3.8-omni-flash-realtime" in make_backend(spec, cfg).url(), spec
    assert is_qwen_omni("qwen:qwen3.8-omni-flash-realtime")
    assert not is_qwen_omni("dashscope-live:qwen3.8-omni-flash")
    assert not is_qwen_omni("qwen:qwen3.5-omni-flash")
    assert not is_qwen_omni(None)


def test_cyrillic_ax_matching():
    candidates = [
        {"role": "AXTextField", "title": "Поиск", "x": 100, "y": 40, "w": 200, "h": 30},
        {"role": "AXButton", "title": "Отправить", "x": 320, "y": 40, "w": 80, "h": 30},
        {"role": "AXRow", "title": "Результат Альфа", "x": 100, "y": 100, "w": 300, "h": 24},
        {"role": "AXRow", "title": "Результат Бета", "x": 100, "y": 140, "w": 300, "h": 24},
    ]
    found_btn = match_ax("нажми кнопку Отправить", candidates)
    assert found_btn is not None and found_btn[0]["title"] == "Отправить"

    found_field = match_ax("поле Поиск", candidates)
    assert found_field is not None and found_field[0]["title"] == "Поиск"

    found_second = match_ax("второй результат", candidates)
    assert found_second is not None and found_second[0]["title"] == "Результат Бета"


def test_live_vendor_registration_and_local_stt_flag(monkeypatch):
    monkeypatch.setenv("DASHSCOPE_API_KEY", "test-dashscope")
    cfg = Config()
    cfg.stt = "fake:hello"
    assert uses_local_stt_pipeline("dashscope-live:deepseek-v4.1-flash-1017")
    assert uses_local_stt_pipeline("compat-live:deepseek:deepseek-flash")
    assert not uses_local_stt_pipeline("gemini-live:gemini-live-1")

    backend = make_backend("dashscope-live:deepseek-v4.1-flash-1017", cfg)
    assert isinstance(backend, OpenAICompatLiveBackend)
    assert backend.provider_spec == "dashscope:deepseek-v4.1-flash-1017"
    assert backend.direct_coordinates is True
    assert backend.full_duplex is True


def test_compat_live_streams_norm1000_actions_and_handles_barge_in():
    async def _run():
        cfg = Config()
        provider = FakeStreamingProvider(
            turns=[
                ["click 500 250\n", 'type "hello"\n', "done\n"],
            ]
        )
        stt = FakeSTT(["открой поиск"])
        backend = OpenAICompatLiveBackend(
            "dashscope:deepseek-v4.1-flash-1017", cfg, provider=provider, stt=stt, silence_ms=150
        )
        await backend.connect("", [])
        await backend.send_frame(Frame(b"\xff\xd8\xff", 1000, 800, 1.0))

        collected: list[LiveEvent] = []

        async def consumer():
            async for ev in backend.events():
                collected.append(ev)
                if ev.kind == "tool_call":
                    await backend.send_tool_result(ev.call_id, ev.name, {"ok": True})
                elif ev.kind == "turn_complete":
                    break

        task = asyncio.create_task(consumer())
        # Feed voiced speech then silence to trigger VAD + STT -> streaming actions.
        await backend.send_audio(_tone_pcm(12000, 240), 16_000)
        await backend.send_audio(_tone_pcm(0, 240), 16_000)

        await asyncio.wait_for(task, timeout=3.0)
        await backend.close()

        tool_calls = [ev for ev in collected if ev.kind == "tool_call"]
        assert len(tool_calls) == 2
        assert tool_calls[0].name == "act"
        assert tool_calls[0].args["lines"] == ["click 500 200 left"]
        assert tool_calls[1].args["lines"] == ['type "hello"']
        assert any(ev.kind == "transcript_in" and ev.text == "открой поиск" for ev in collected)

    asyncio.run(_run())


def test_compat_live_barge_in_cancels_inflight_stream():
    async def _run():
        cfg = Config()
        provider = FakeStreamingProvider(
            turns=[
                ["click 100 100\n", "click 200 200\n", "done\n"],
                ['say "Понял"\n', "done\n"],
            ],
            delay_s=0.25,
        )
        stt = FakeSTT(["стой, просто скажи"])
        backend = OpenAICompatLiveBackend(
            "dashscope:deepseek-v4.1-flash-1017", cfg, provider=provider, stt=stt, silence_ms=150
        )
        await backend.connect("", [])
        await backend.send_frame(Frame(b"\xff\xd8\xff", 1000, 800, 1.0))

        collected: list[LiveEvent] = []

        async def consumer():
            async for ev in backend.events():
                collected.append(ev)
                if ev.kind == "tool_call":
                    await backend.send_tool_result(ev.call_id, ev.name, {"ok": True})
                elif ev.kind == "turn_complete":
                    break

        task = asyncio.create_task(consumer())
        await backend.send_text("сделай клики")
        await asyncio.sleep(0.08)
        # User speaks over the in-flight stream -> barge-in cancels turn 1 immediately.
        await backend.send_audio(_tone_pcm(12000, 240), 16_000)
        await backend.send_audio(_tone_pcm(0, 240), 16_000)

        await asyncio.wait_for(task, timeout=4.0)
        await backend.close()

        assert any(ev.kind == "interrupted" for ev in collected)
        assert any(ev.kind == "transcript_out" and ev.text == "Понял" for ev in collected)

    asyncio.run(_run())


def test_live_preview_reused_only_for_unchanged_speech():
    async def run():
        cfg = Config()
        cfg.stt_early = "on"
        for more in (False, True):
            stt = FakeSTT(["Пролистай вниз. Пролистай вниз.", "стоп"])
            provider = FakeStreamingProvider([])
            backend = OpenAICompatLiveBackend("fake:test", cfg, provider=provider, stt=stt, silence_ms=150)
            await backend.connect("", [])
            await backend.send_frame(Frame(b"frame", 1000, 800, 1.0))
            await backend.send_audio(_tone_pcm(12000, 600), 16000)
            await asyncio.sleep(0)
            assert stt.calls == 1 and not backend._pending_tools
            if more:
                await backend.send_audio(_tone_pcm(12000, 180), 16000)
            await backend.send_audio(_tone_pcm(0, 210), 16000)
            await asyncio.gather(*backend._stt_tasks)
            await asyncio.sleep(0)
            assert stt.calls == 1 + int(more)
            assert len(backend._pending_tools) == int(not more)
            assert not provider.calls
            await backend.close()

    asyncio.run(run())


def test_live_batch_and_guide_filter():
    async def run():
        for guide in (True, False):
            provider = FakeStreamingProvider([["click 500 250\nclick 500 300\ncircle 500 500 30\ndone\n"]])
            backend = OpenAICompatLiveBackend("fake:test", Config(), provider=provider, stt=FakeSTT([]))
            backend.configure_session(guide, "Use Mail")
            await backend.connect("", [])
            await backend.send_frame(Frame(b"frame", 1000, 800, 1.0))
            await backend.send_text("show me")
            calls = []
            async with asyncio.timeout(2):
                async for ev in backend.events():
                    if ev.kind == "tool_call":
                        calls.append(ev)
                        await backend.send_tool_result(ev.call_id, ev.name, {"ok": True})
                    if ev.kind == "turn_complete":
                        break
            assert "Use Mail" in backend._system_prompt
            assert [c.name for c in calls] == (["draw"] if guide else ["act", "draw"])
            if not guide:
                assert len(calls[0].args["lines"]) == 2
            await backend.close()

    asyncio.run(run())


def test_early_navigation_requires_stable_audio_and_screen_and_never_repeats():
    async def run(guide=False, enabled=True, change_frame=False, correction=False):
        cfg = Config()
        cfg.stt_early = "on"
        provider = FakeStreamingProvider([])
        stt = FakeSTT(["пролистай вниз", "пролистай вниз", "стоп" if correction else "пролистай вниз"])
        backend = OpenAICompatLiveBackend("fake:test", cfg, provider=provider, stt=stt)
        backend.configure_session(guide, "", early_navigation=enabled)
        await backend.connect("", [])
        await backend.send_frame(Frame(b"a", 1000, 800, 1.0))
        await backend.send_audio(_tone_pcm(12000, 600), 16000)
        await backend._preview
        assert not backend._pending_tools
        if change_frame:
            await backend.send_frame(Frame(b"b", 1000, 800, 1.3))
        await backend.send_audio(_tone_pcm(12000, 300), 16000)
        await backend._preview
        await asyncio.sleep(0)
        assert backend._speaking
        if guide or not enabled or change_frame:
            assert not backend._pending_tools
            await backend.close()
            return
        assert len(backend._pending_tools) == 1
        await backend.send_audio(_tone_pcm(12000, 300), 16000)
        await backend._preview
        await backend.send_audio(_tone_pcm(0, 390), 16000)
        await asyncio.gather(*backend._stt_tasks)
        await asyncio.sleep(0)
        assert bool(backend._pending_tools) != correction
        await backend.close()
        calls = [ev async for ev in backend.events() if ev.kind == "tool_call"]
        assert len(calls) == 1 and calls[0].args["lines"] == ["scroll 500 400 0 360"]
        assert not provider.calls

    for options in ({}, {"enabled": False}, {"guide": True}, {"change_frame": True}, {"correction": True}):
        asyncio.run(run(**options))


def test_navigation_opens_and_quits_any_app_by_spoken_name():
    """No app whitelist: Russian or English open/quit of any app is an
    instant intent. Guide mode and custom instructions still opt out."""
    from rafi import instant

    for guide, extra in ((False, ""), (True, ""), (False, "Use Mail")):
        backend = OpenAICompatLiveBackend("fake:test", Config(), provider=FakeStreamingProvider([]), stt=FakeSTT([]))
        backend.configure_session(guide, extra)
        try:
            if guide or extra:
                assert backend._navigation("открой Chrome") is None
                assert backend._navigation("закрой Chrome") is None
            else:
                assert backend._navigation("открой Chrome") == instant.Intent("open", text="Chrome")
                assert backend._navigation("открой Сафари") == instant.Intent("open", text="Сафари")
                assert backend._navigation("open Telegram") == instant.Intent("open", text="Telegram")
                assert backend._navigation("закрой Chrome") == instant.Intent("quit", text="Chrome")
                assert backend._navigation("quit Safari") == instant.Intent("quit", text="Safari")
                assert backend._navigation("открой Chrome и нажми кнопку") is None
        finally:
            asyncio.run(backend.close())


def test_live_symbolic_click_is_kept_before_typing():
    from rafi.live.openai_compat_live import LiveLineParser

    parser = LiveLineParser(width=436, height=384, space=NORM1000)
    assert not parser.feed('click @"sea')
    commands = parser.feed('rch field"\ntype "Jev"\npress enter\n')
    assert [c.raw for c in commands] == ['click @"search field"', 'type "Jev"', "press enter"]


def test_streamed_quit_waits_for_client_before_saying_closed():
    async def run(ok):
        provider = FakeStreamingProvider([['quit "Safari"\n', 'say "Закрыто"\ndone\n']])
        backend = OpenAICompatLiveBackend(
            "fake:test", Config(stt_language="ru"), provider=provider, stt=FakeSTT([])
        )
        await backend.connect("", [])
        await backend.send_frame(Frame(b"a", 1000, 800, 1.0))
        await backend.send_text("Заверши работу Safari и сообщи результат")
        replies = []
        async for event in backend.events():
            if event.kind == "tool_call" and event.name == "act":
                assert event.args["lines"] == ['quit "Safari"']
                await asyncio.sleep(0)
                assert backend._events_q.empty()
                await backend.send_tool_result(event.call_id, event.name, {"ok": ok})
            elif event.kind == "tool_call":
                assert ok and event.name == "say"
                await backend.send_tool_result(event.call_id, event.name, {"ok": True})
            elif event.kind == "transcript_out":
                replies.append(event.text)
            elif event.kind == "turn_complete":
                break
        await backend.close()
        assert replies == (["Закрыто"] if ok else ["Не удалось подтвердить закрытие приложения."])

    for ok in (False, True):
        asyncio.run(asyncio.wait_for(run(ok), 4))
