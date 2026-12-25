"""When the chosen Live model does not connect: another one of the same company."""

import asyncio
from unittest.mock import AsyncMock

import pytest

from rafi.config import Config
from rafi.live import FALLBACKS, fallbacks
from rafi.live.fake import FakeLiveBackend
from rafi.providers.base import ProviderError
from rafi.server.session import Session


def test_only_gemini_has_a_fallback():
    assert fallbacks("gemini-live:gemini-live-1") == ("gemini-live:gemini-4-live",)
    assert fallbacks("qwen:qwen3.8-omni-flash-realtime") == fallbacks("ollama:gemma4") == ()


def _session(owner=True, **cfg):
    s = Session(Config(provider="fake:scripted", decider="local", grounder="", **cfg))
    s.owner = owner
    s.emit = AsyncMock()
    return s


def test_live_start_falls_back_to_the_same_company(monkeypatch, capsys):
    monkeypatch.setitem(FALLBACKS, ("fake", "primary"), ("fake:fixture",))
    real_connect = FakeLiveBackend.connect

    async def connect(self, system, tools):
        if self.model == "primary":
            raise ProviderError("Gemini Live setup error: RESOURCE_EXHAUSTED")
        await real_connect(self, system, tools)

    monkeypatch.setattr(FakeLiveBackend, "connect", connect)

    async def run():
        s = _session()
        try:
            await s.live_start("fake:primary")
            assert s.live is not None and s.live.backend.name == "fake:fixture"
            on = [c for c in s.emit.await_args_list if c.args == ("live.state",)][-1]
            assert on.kwargs["on"] is True and on.kwargs["provider"] == "fake:fixture"
        finally:
            await s.close()

    asyncio.run(run())
    err = capsys.readouterr().err
    assert "RESOURCE_EXHAUSTED" in err and "using fake:fixture" in err


def test_live_start_reports_the_first_reason_when_every_model_fails(monkeypatch):
    monkeypatch.setitem(FALLBACKS, ("fake", "primary"), ("fake:second",))
    reasons = iter(["quota on primary", "quota on second"])

    async def connect(self, system, tools):
        raise ProviderError(next(reasons))

    monkeypatch.setattr(FakeLiveBackend, "connect", connect)

    async def run():
        s = _session()
        try:
            with pytest.raises(ValueError):
                await s.live_start("fake:primary")
            assert s.live is None
            off = s.emit.await_args
            assert off.kwargs["on"] is False and off.kwargs["provider"] == "fake:primary"
            assert "quota on primary" in off.kwargs["error"]
        finally:
            await s.close()

    asyncio.run(run())


def test_a_client_other_than_the_app_gets_only_allowed_fallbacks(monkeypatch, capsys):
    monkeypatch.setitem(FALLBACKS, ("fake", "fixture"), ("gemini-live:gemini-4-live",))
    # Without a key the Gemini fallback could never reach Google, even if tried.
    monkeypatch.delenv("GEMINI_API_KEY", raising=False)
    monkeypatch.delenv("GOOGLE_API_KEY", raising=False)

    async def connect(self, system, tools):
        raise ProviderError("down")

    monkeypatch.setattr(FakeLiveBackend, "connect", connect)

    async def run():
        s = _session(owner=False, live_provider="fake:fixture")
        try:
            with pytest.raises(ValueError):
                await s.live_start()
        finally:
            await s.close()

    asyncio.run(run())
    err = capsys.readouterr().err
    assert "(fake:fixture)" in err
    assert "gemini-4-live" not in err  # not in the brain's config: never tried
