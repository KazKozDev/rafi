"""The streaming executor: lines run as they are written, elements by number."""

import asyncio
import json
from unittest.mock import AsyncMock

import pytest

from rafi.live.base import LiveEvent
from rafi.server.stream import DO_PROMPT
from test_background_recovery import planner
from test_live import local_session
from test_live_on_demand import helped_agent, until

FIELD = dict(role="AXTextField", placeholder="Search", x=900, y=558, w=260, h=20)
SEND = dict(role="AXButton", title="Send message", x=100, y=100, w=60, h=20)


def session(monkeypatch, turns, elements):
    seen = []
    planner(monkeypatch, turns, seen)
    s, _ = local_session()
    s.cfg.live_executor, s.cfg.provider = "stream", "dashscope:qwen3.8-omni-flash"
    s.target_app, s.cfg.app_response_timeout_s = None, 0.1
    s.ax_query = AsyncMock(return_value=elements)
    sent, asked, plain = [], [], s.ws.send

    async def send(m):
        ev = json.loads(m) if isinstance(m, str) else {}
        if ev.get("type") == "computer.commands":
            sent.extend(c["line"] for c in ev["data"]["cmds"])
        if ev.get("type") == "confirm.request":
            asked.append(ev["data"])
        await plain(m)

    s.ws.send = send
    return s, seen, sent, asked


def run(s, text):
    async def go():
        try:
            assert await s.type_to_live(text, {"provider": None}) is False  # not for Live
            task = await s.start(text, user=True)
            await asyncio.wait_for(s.job, 10)
            return s.describe(s.tasks.get(task["task_id"]))
        finally:
            await s.close()

    return asyncio.run(go())


def test_lines_of_one_reply_run_on_the_elements_and_done_waits_for_the_screen(monkeypatch):
    turns = [['type #1 "youtube"', "press enter", 'done "found"'], ['done "found"']]
    s, seen, sent, _ = session(monkeypatch, turns, [FIELD])
    told = run(s, "look it up")
    assert [line.split()[0] for line in sent] == ["click", "type", "press"]
    assert sent[0].startswith("click 1030 568") and sent[1] == 'type "youtube"'
    assert '#1' in seen[0][1] and "Search" in seen[0][1]
    assert len(seen) == 2 and "before you saw the effect" in seen[1][1]
    assert told["state"] == "done"


def test_a_question_is_answered_in_one_reply(monkeypatch):
    s, seen, sent, _ = session(monkeypatch, [['done "Hello!"']], [])
    told = run(s, "hello there friend")
    assert not sent and len(seen) == 1 and told["notes"][-1] == "Hello!"


def test_a_numbered_send_button_still_asks_the_user(monkeypatch):
    s, _, sent, asked = session(monkeypatch, [["press #1"], ['done "sent"']], [SEND])
    run(s, "look at the chat")
    assert asked and [line.split()[0] for line in sent] == ["click"]


@pytest.mark.parametrize("busy", [False, True])
def test_live_only_listens_and_hands_the_request_over(monkeypatch, busy):
    async def go():
        s, agent, sent, ended = await helped_agent(monkeypatch)
        agent.does = True
        try:
            agent.request = "вбей там ютуб"
            if busy:
                s.planning = type("Running", (), {"steer": lambda self, text: steered.append(text)})()
            steered = []
            await agent._tool(LiveEvent("tool_call", name="do", call_id="1", args={"request": "type YouTube there"}))
            if busy:
                assert steered == ["type YouTube there"]
                s.start.assert_not_awaited()
            else:
                options = s.start.await_args.kwargs
                assert s.tasks.get(options["key"]).title == "type YouTube there" and "verified" not in options
        finally:
            s.planning = None
            ended.set()
            await s.close()

    asyncio.run(go())


def test_live_in_front_of_the_executor_has_no_hands(monkeypatch):
    async def go():
        s, agent, _, ended = await helped_agent(monkeypatch)
        try:
            agent.does = True
            agent.backend.connect = AsyncMock()
            await agent.start()
            prompt, tools = agent.backend.connect.await_args.args
            assert prompt.startswith(DO_PROMPT) and [t.name for t in tools] == ["do", "stop"]
        finally:
            ended.set()
            await s.close()

    asyncio.run(go())


@pytest.mark.parametrize("echo", [True, False])
def test_the_user_is_heard_while_the_executor_works(monkeypatch, echo):
    async def go():
        s, agent, _, ended = await helped_agent(monkeypatch)
        try:
            agent.does = agent.at_work = agent.half_duplex = True
            agent.echo = agent.echo if echo else None
            assert not agent._deaf()
            agent.playing_until = s.clock.now() + 5  # it speaks: without a canceller it would hear itself
            assert agent._deaf() is not echo
        finally:
            ended.set()
            await s.close()

    asyncio.run(go())


def test_the_word_stop_ends_the_work_and_a_word_meanwhile_keeps_the_final_reply(monkeypatch):
    async def go():
        s, agent, _, ended = await helped_agent(monkeypatch)
        agent.does, agent._send_with_screen = True, AsyncMock()
        try:
            await agent._tool(LiveEvent("tool_call", name="do", call_id="1", args={"request": "open mail"}))
            await agent._on_event(LiveEvent("activity", active=True))  # the user says something
            await agent._on_event(LiveEvent("activity", active=False))
            agent.reply_due = False
            ended.set()
            await until(lambda: agent._send_with_screen.await_count)
            assert "Give the user the final reply" in agent._send_with_screen.await_args.args[0]
            s.stop = AsyncMock()
            await agent._tool(LiveEvent("tool_call", name="stop", call_id="2", args={}))
            s.stop.assert_awaited_once()
        finally:
            ended.set()
            del s.stop
            await s.close()

    asyncio.run(go())


def test_each_spoken_request_is_a_task_of_its_own_that_knows_the_conversation(monkeypatch):
    async def go():
        s, agent, _, ended = await helped_agent(monkeypatch)
        agent.does, agent._send_with_screen = True, AsyncMock()

        async def ask(n, said, request):
            await agent._on_event(LiveEvent("transcript_in", text=said, final=True))
            await agent._tool(LiveEvent("tool_call", name="do", call_id=n, args={"request": request}))
            options = s.start.await_args.kwargs
            agent.reply_due = False  # its short answer to the hand-over is over
            ended.set()
            await until(lambda: agent._send_with_screen.await_count == int(n))
            ended.clear()
            return options["key"], s.tasks.get(options["key"]).title, options["hints"][0]

        try:
            first, title, _ = await ask("1", "open my mail", "Open the mail")
            assert title == "Open the mail"
            second, title, told = await ask("2", "write hello but do not send it", "Write hello in the reply")
            assert second != first and title == "Write hello in the reply"
            assert "open my mail" in told and "do not send it" in told  # the limit is not lost on the way
            assert s.tasks.get(first).status == "done" and s.typed_task == second
        finally:
            ended.set()
            await s.close()

    asyncio.run(go())
