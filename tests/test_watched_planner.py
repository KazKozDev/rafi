"""The user is told when the model is silent for long."""

import asyncio
from unittest.mock import AsyncMock

import pytest

from rafi.providers.base import ProviderError
from rafi.providers.watched import WatchedProvider
from test_live import local_session

LATE_S, NEVER = 0.05, 60


class Model:
    name, timing = "fake:model", object()

    def __init__(self, delay=0, chunks=("done", ' "ok"\n'), error=None):
        self.delay, self.chunks, self.error = delay, chunks, error
        self.asked, self.closed = 0, False

    async def stream(self, messages, **options):
        self.asked += 1
        try:
            await asyncio.sleep(self.delay)
            if self.error:
                raise self.error
            for chunk in self.chunks:
                yield chunk
        finally:
            self.closed = True


def watched(model):
    late, lines = AsyncMock(), []
    return WatchedProvider(model, late=late, report=lines.append, late_after_s=LATE_S), late, lines


async def read(provider):
    return "".join([chunk async for chunk in provider.stream(["secret words"], images=())])


def told(late):
    return [c.args[0] for c in late.await_args_list]


@pytest.mark.parametrize("delay, cards", [(0, []), (LATE_S * 2, [True, False])])
def test_the_model_is_asked_once_and_a_long_silence_is_told(delay, cards):
    async def go():
        model = Model(delay)
        provider, late, lines = watched(model)
        assert await read(provider) == 'done "ok"\n'
        assert model.asked == 1 and told(late) == cards and provider.timing is model.timing
        assert len(lines) == 1 and lines[0].startswith("model reply ok: began")
        assert "secret" not in lines[0] and "done" not in lines[0]

    asyncio.run(go())


def test_a_failure_is_raised_and_an_empty_reply_stays_empty():
    async def go():
        provider, _, lines = watched(Model(error=ProviderError("busy", status=503)))
        with pytest.raises(ProviderError, match="busy"):
            await read(provider)
        assert "failed" in lines[0]
        provider, _, lines = watched(Model(chunks=()))
        assert await read(provider) == "" and "empty" in lines[0]

    asyncio.run(go())


def test_stop_ends_the_request_and_the_card():
    async def go():
        model = Model(NEVER)
        provider, late, lines = watched(model)
        reading = asyncio.create_task(read(provider))
        await asyncio.sleep(LATE_S * 2)
        reading.cancel()
        await asyncio.gather(reading, return_exceptions=True)
        assert model.closed and told(late) == [True, False] and "cut short" in lines[0]

    asyncio.run(go())


def test_a_reply_nobody_reads_to_the_end_is_no_failure():
    async def go():
        model = Model()
        provider, _, lines = watched(model)
        reply = provider.stream([])
        await anext(reply)
        await reply.aclose()
        assert model.closed and "cut short" in lines[0]

    asyncio.run(go())


@pytest.mark.parametrize(
    "spec, executor, planning, watches",
    [
        ("dashscope:qwen3.8-omni-flash", "stream", True, True),
        ("dashscope:qwen3.8-omni-flash", "tools", True, False),
        ("dashscope:qwen3.8-omni-flash", "stream", False, False),
        ("ollama:gemma4:e4b", "stream", True, False),  # slow by nature, on this computer
    ],
)
def test_only_a_hosted_planner_in_front_of_the_user_is_watched(monkeypatch, spec, executor, planning, watches):
    monkeypatch.setattr("rafi.server.session.get_provider", lambda *_: Model())
    s, _ = local_session()
    s.cfg.live_executor = executor
    assert isinstance(s._planner_model(spec, planning), WatchedProvider) is watches


def test_the_card_speaks_the_users_language_and_is_taken_away():
    async def go():
        s, _ = local_session()
        s.cfg.stt_language, s.emit = "ru", AsyncMock()
        await s._model_is_late(True)
        await s._model_is_late(False)
        shown, gone = s.emit.await_args_list
        assert shown.args == ("say",) and "Модель" in shown.kwargs["text"]
        assert gone.args == ("live.transcript",) and gone.kwargs == {"role": "user", "text": "", "final": False}

    asyncio.run(go())
