"""A request is carried out at once: Rafi neither says it back nor says "on it"."""

import asyncio
import json
from contextlib import asynccontextmanager
from unittest.mock import AsyncMock, Mock

import pytest

from rafi.live import IdleRules
from rafi.live.base import LiveEvent
from rafi.live.qwen import HEARD, QwenOmniBackend
from rafi.server import stream
from test_live_on_demand import helped_agent, sent_types, until
from test_stream_executor import run, session

ITEM, REPLY = "conversation.item.create", "response.create"
DO = LiveEvent("tool_call", name="do", call_id="1", args={"request": "open mail"})
STOP = LiveEvent("tool_call", name="stop", call_id="2", args={})


@asynccontextmanager
async def voice_agent(monkeypatch):
    s, agent, _, ended = await helped_agent(monkeypatch)
    agent.does = agent.speak = True
    s.emit_media, s.emit, s.stop = AsyncMock(), AsyncMock(), AsyncMock()
    s.describe = lambda task: {"title": "Open mail", "state": "done", "notes": ["Mail is open."]}
    b = agent.backend
    b.silent_results = b.response_per_result = True
    b.send_text, b.tell, b.send_tool_result = AsyncMock(), AsyncMock(), AsyncMock()
    try:
        yield s, agent, ended
    finally:
        s.planning = None
        ended.set()
        await s.close()


async def hear(agent):
    await agent._on_event(LiveEvent("activity", active=True))
    await agent._on_event(LiveEvent("activity", active=False))


async def speak(agent, words):
    await agent._on_event(LiveEvent("transcript_out", text=words))
    await agent._on_event(LiveEvent("audio_out", audio=words.encode()))


def voice(s):
    return b"".join(c.args[1] for c in s.emit_media.await_args_list).decode()


def shown(s):
    """Everything of the agent the user can read, partial text too."""
    return [
        c.kwargs["text"]
        for c in s.emit.await_args_list
        if c.args[0] == "live.transcript" and c.kwargs["role"] == "agent"
    ]


async def answered(agent, count=1):
    await until(lambda: agent.backend.send_tool_result.await_count == count)
    await asyncio.sleep(0)


def test_the_request_said_back_before_the_call_is_not_heard_shown_or_kept(monkeypatch):
    async def go():
        async with voice_agent(monkeypatch) as (s, agent, _):
            await hear(agent)
            await speak(agent, "You want me to open Mail.")
            await agent._on_event(DO)
            await speak(agent, " On it.")
            await agent._on_event(LiveEvent("turn_complete"))
            await answered(agent)
            assert voice(s) == "" and shown(s) == []
            assert not any("open Mail." in line for line in agent.log.lines())

    asyncio.run(go())


@pytest.mark.parametrize("response_ends_first", [True, False])
def test_the_hand_over_asks_for_no_reply_and_none_is_due(monkeypatch, response_ends_first):
    async def go():
        async with voice_agent(monkeypatch) as (s, agent, _):
            await hear(agent)
            await agent._on_event(DO)
            if response_ends_first:
                await agent._on_event(LiveEvent("turn_complete"))
                await answered(agent)
            else:
                await answered(agent)
                assert agent.reply_due  # its response is still coming in
                await agent._on_event(LiveEvent("turn_complete"))
            assert agent.backend.send_tool_result.await_args.kwargs == {"respond": False}
            assert not agent.reply_due

    asyncio.run(go())


def test_the_result_is_said_at_once_when_the_work_has_ended(monkeypatch):
    async def go():
        async with voice_agent(monkeypatch) as (s, agent, ended):
            await hear(agent)
            await agent._on_event(DO)
            await agent._on_event(LiveEvent("turn_complete"))
            await answered(agent)
            ended.set()
            async with asyncio.timeout(1):  # not REPLY_END_S
                await until(lambda: agent.backend.send_text.await_count)
            await speak(agent, "Mail is open.")
            assert voice(s) == "Mail is open."  # before its reply is complete
            await agent._on_event(LiveEvent("turn_complete"))
            assert voice(s) == "Mail is open."

    asyncio.run(go())


def test_live_closes_by_itself_after_silent_work(monkeypatch):
    async def go():
        async with voice_agent(monkeypatch) as (s, agent, ended):
            agent.speak = False  # the result is shown, the model has nothing left to say
            await hear(agent)
            await agent._on_event(DO)
            await agent._on_event(LiveEvent("turn_complete"))
            await answered(agent)
            ended.set()
            await until(lambda: agent.backend.tell.await_count)
            await asyncio.sleep(0.01)
            assert shown(s) == ["Mail is open."]
            agent.last_event_t = agent.last_work_t = s.clock.now() - 4.5  # past after_reply_s, before stuck_s
            assert agent.idle_under(IdleRules())

    asyncio.run(go())


def test_a_correction_is_added_without_a_reply(monkeypatch):
    async def go():
        async with voice_agent(monkeypatch) as (s, agent, _):
            steered = []
            s.planning = type("Running", (), {"steer": lambda self, text: steered.append(text)})()
            await hear(agent)
            await agent._on_event(DO)
            await agent._on_event(LiveEvent("turn_complete"))
            await answered(agent)
            assert steered == ["open mail"] and not agent.reply_due

    asyncio.run(go())


def test_work_that_could_not_start_still_gets_a_reply(monkeypatch):
    async def go():
        async with voice_agent(monkeypatch) as (s, agent, _):
            s.start = AsyncMock(side_effect=ValueError("no model"))
            await hear(agent)
            await agent._on_event(DO)
            await agent._on_event(LiveEvent("turn_complete"))
            await answered(agent)
            assert "respond" not in agent.backend.send_tool_result.await_args.kwargs and agent.reply_due
            await speak(agent, "I could not start.")
            await agent._on_event(LiveEvent("turn_complete"))
            assert voice(s) == "I could not start." and not agent.reply_due

    asyncio.run(go())


def test_newer_words_of_the_user_still_get_their_answer(monkeypatch):
    async def go():
        async with voice_agent(monkeypatch) as (s, agent, _):
            release = asyncio.Event()

            async def slow(*_, **__):
                await release.wait()

            agent.backend.send_tool_result = AsyncMock(side_effect=slow)
            await hear(agent)
            await agent._on_event(DO)
            await agent._on_event(LiveEvent("turn_complete"))
            await answered(agent)
            await hear(agent)
            release.set()
            await asyncio.sleep(0.01)
            assert agent.reply_due

    asyncio.run(go())


@pytest.mark.parametrize("calls", [(DO, STOP), (STOP, DO)])
def test_a_stop_in_the_same_response_keeps_its_reply_due(monkeypatch, calls):
    async def go():
        async with voice_agent(monkeypatch) as (s, agent, _):
            await hear(agent)
            for n, call in enumerate(calls, 1):
                await agent._on_event(call)
                await answered(agent, n)
            await agent._on_event(LiveEvent("turn_complete"))
            assert agent.reply_due

    asyncio.run(go())


def test_an_answer_without_work_arrives_whole(monkeypatch):
    async def go():
        async with voice_agent(monkeypatch) as (s, agent, _):
            await hear(agent)
            await speak(agent, "What should ")
            await speak(agent, "I write?")
            assert voice(s) == "" and shown(s) == []  # a call could still follow
            await agent._on_event(LiveEvent("turn_complete"))
            assert voice(s) == "What should I write?" and shown(s) == ["What should I write?"]

    asyncio.run(go())


@pytest.mark.parametrize(
    "order, sent",
    [
        ([("do", False)], [ITEM]),
        ([("stop", True)], [ITEM, REPLY]),
        ([("do", False), ("stop", True)], [ITEM, ITEM, REPLY]),
        ([("stop", True), ("do", False)], [ITEM, ITEM, REPLY]),
        ([("do", False), ("do", False)], [ITEM, ITEM]),
    ],
)
def test_qwen_is_asked_for_a_reply_only_when_a_result_wants_one(order, sent):
    async def go():
        b = QwenOmniBackend("qwen3.8-omni-flash-realtime", api_key="test")
        b._ws = Mock(send=AsyncMock())
        b._open_calls = frozenset(str(n) for n in range(len(order)))
        for n, (name, respond) in enumerate(order):
            await b.send_tool_result(str(n), name, {"ok": True}, respond=respond)
        assert sent_types(b._ws) == sent and not b._reply_owed
        first = json.loads(b._ws.send.await_args_list[0].args[0])
        assert first["item"]["type"] == "function_call_output"

    asyncio.run(go())


def test_the_models_are_told_to_act_first():
    assert "Never say the request back" in stream.DO_PROMPT
    assert "never announce the work or say the task back" in stream.HINT
    assert "Never say it back" in HEARD


@pytest.mark.parametrize("state, heard", [("done", False), ("stopped", True)])
def test_finished_actions_are_not_reported_but_a_problem_is(monkeypatch, state, heard):
    async def go():
        async with voice_agent(monkeypatch) as (s, agent, ended):
            s.describe = lambda task: {"title": "Open mail", "state": state, "notes": ["Mail is open."]}
            s.unspoken = {t.id for t in s.tasks.recent(8)}
            await hear(agent)
            await agent._on_event(DO)
            await agent._on_event(LiveEvent("turn_complete"))
            await answered(agent)
            ended.set()
            b = agent.backend
            await until(lambda: b.tell.await_count or b.send_text.await_count)
            await asyncio.sleep(0.01)
            assert bool(b.send_text.await_count) is heard and shown(s) == []
            assert b.tell.await_count == (0 if heard else 1)  # the model still learns how it ended
            assert agent.reply_due is heard

    asyncio.run(go())


@pytest.mark.parametrize(
    "written, note, silent",
    [("[done] Mail is open.", "Mail is open.", True), ("Two new letters.", "Two new letters.", False)],
)
def test_the_mark_of_a_report_silences_it_and_stays_out_of_history(monkeypatch, written, note, silent):
    s, *_ = session(monkeypatch, [[f'done "{written}"']], [])
    told = run(s, "look at the mail")
    assert told["state"] == "done" and told["notes"][-1] == note
    assert (told["task_id"] in s.unspoken) is silent


def test_a_mark_without_words_still_leaves_a_result():
    assert stream.only_reports("[DONE] ") == (True, "done")
    assert stream.REPORT in stream.HINT
