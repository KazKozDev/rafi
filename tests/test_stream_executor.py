"""The streaming executor: lines run as they are written, elements by number."""

import asyncio
import json
from unittest.mock import AsyncMock, Mock

import pytest

from rafi.live import IdleRules
from rafi.live.base import LiveEvent
from rafi.server.session import wake_name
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


@pytest.mark.parametrize("still", [False, True])
def test_done_in_the_same_reply_counts_only_when_the_screen_reacted(monkeypatch, still):
    turns = [['type #1 "youtube\\n"', 'done "found"'], ['done "found"']]
    s, seen, sent, _ = session(monkeypatch, turns, [FIELD])
    if still:
        freeze(monkeypatch, s)
        monkeypatch.setattr(s.ring, "wait_change_after", AsyncMock(return_value=None))
    told = run(s, "look it up")
    assert [line.split()[0] for line in sent] == ["click", "type", "press"]
    assert sent[0].startswith("click 1030 568") and sent[1] == 'type "youtube"'
    assert "#1" in seen[0][1] and "Search" in seen[0][1]
    assert len(seen) == (2 if still else 1) and told["state"] == "done"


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
            agent.echo = Mock() if echo else None  # the canceller's library is installed on macOS only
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
        agent.does, agent.backend.send_text = True, AsyncMock()
        try:
            await agent._tool(LiveEvent("tool_call", name="do", call_id="1", args={"request": "open mail"}))
            await agent._on_event(LiveEvent("activity", active=True))  # the user says something
            await agent._on_event(LiveEvent("activity", active=False))
            agent.reply_due = False
            ended.set()
            await until(lambda: agent.backend.send_text.await_count)
            assert "Tell the user now" in agent.backend.send_text.await_args.args[0]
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
        agent.does, agent.backend.send_text = True, AsyncMock()

        async def ask(n, said, request):
            await agent._on_event(LiveEvent("transcript_in", text=said, final=True))
            await agent._tool(LiveEvent("tool_call", name="do", call_id=n, args={"request": request}))
            options = s.start.await_args.kwargs
            agent.reply_due = False  # its short answer to the hand-over is over
            ended.set()
            await until(lambda: agent.backend.send_text.await_count == int(n))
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


def test_the_model_sees_what_a_field_holds_and_what_it_did_to_which_element(monkeypatch):
    chat = dict(role="AXStaticText", value="See you at six", x=100, y=300, w=200, h=20)
    turns = [['type #1 "youtube"'], ['done "typed"']]
    s, seen, _, _ = session(monkeypatch, turns, [{**FIELD, "value": "youtube"}, chat])
    run(s, "look it up")
    assert '"Search" = "youtube"' in seen[1][1] and "See you at six" in seen[1][1]
    done = next(line for line in seen[1][1].splitlines() if line.startswith("Confirmed commands"))
    assert 'type "youtube"' in done and '"Search"' in done and "(ok" in done


def test_the_same_step_again_is_pointed_out_even_when_the_screen_changed(monkeypatch):
    turns = [['type #1 "youtube"'], ['type #1 "youtube"'], ['done "typed"']]
    s, seen, _, _ = session(monkeypatch, turns, [FIELD])
    run(s, "look it up")
    assert "same actions" not in seen[1][1]
    assert "same actions" in seen[2][1]


@pytest.mark.parametrize("correction", [False, True])
def test_the_result_is_spoken_once_when_the_work_has_ended(monkeypatch, correction):
    async def speak(agent, words):
        await agent._on_event(LiveEvent("transcript_out", text=words))
        await agent._on_event(LiveEvent("audio_out", audio=words.encode()))
        await agent._on_event(LiveEvent("turn_complete"))

    async def go():
        s, agent, _, ended = await helped_agent(monkeypatch)
        agent.does = agent.speak = True
        agent.backend.send_text, s.emit_media = AsyncMock(), AsyncMock()
        try:
            await agent._tool(LiveEvent("tool_call", name="do", call_id="1", args={"request": "close Safari"}))
            if correction:
                s.planning = type("Running", (), {"steer": lambda self, text: None})()
                await agent._on_event(LiveEvent("activity", active=True))
                await agent._on_event(LiveEvent("activity", active=False))
                await agent._tool(LiveEvent("tool_call", name="do", call_id="2", args={"request": "and Mail"}))
            await speak(agent, "Safari is closed.")  # too early: nothing has ended yet
            s.emit_media.assert_not_awaited()
            s.planning = None
            ended.set()
            await until(lambda: agent.backend.send_text.await_count)
            await speak(agent, "Safari has been closed.")
            assert [c.args[1] for c in s.emit_media.await_args_list] == [b"Safari has been closed."]
        finally:
            s.planning = None
            ended.set()
            await s.close()

    asyncio.run(go())


def freeze(monkeypatch, s):
    """No frame ever counts as a change."""
    monkeypatch.setattr(type(s.ring), "changes", property(lambda self: 0, lambda self, n: None), raising=False)


@pytest.mark.parametrize("first", ["press #1", 'type #1 "one"'])
def test_text_is_typed_into_a_field_clicked_before_on_a_still_screen(monkeypatch, first):
    s, _, sent, _ = session(monkeypatch, [[first], ['type #1 "two"'], ['done "typed"']], [FIELD])
    freeze(monkeypatch, s)
    assert run(s, "look it up")["state"] == "done"
    assert 'type "two"' in sent


@pytest.mark.parametrize("still, clicks", [(True, 1), (False, 2)])
def test_a_click_that_changed_nothing_is_not_sent_again(monkeypatch, still, clicks):
    turns = [["click 130 196"], ["click 130 196"], ['done "opened"']]
    s, seen, sent, _ = session(monkeypatch, turns, [])
    if still:
        freeze(monkeypatch, s)
    told = run(s, "look at the chat")
    assert len([line for line in sent if line.startswith("click")]) == clicks
    assert len(seen) == 3 and "same actions" in seen[2][1] and told["state"] == "done"


@pytest.mark.parametrize("silence", ["NOTHING_LEFT", ""])
def test_after_only_the_name_it_says_nothing_and_waits_for_the_request(monkeypatch, silence):
    async def go():
        s, agent, _, ended = await helped_agent(monkeypatch)
        agent.does = agent.speak = True
        s.emit_media, s.emit = AsyncMock(), AsyncMock()

        async def hear(said, reply):
            await agent._on_event(LiveEvent("activity", active=True))
            await agent._on_event(LiveEvent("activity", active=False))
            await agent._on_event(LiveEvent("audio_out", audio=b"first "))  # may come before its text
            await agent._on_event(LiveEvent("transcript_out", text=reply))
            await agent._on_event(LiveEvent("audio_out", audio=b"second"))
            await agent._on_event(LiveEvent("turn_complete"))
            await agent._on_event(LiveEvent("transcript_in", text=said, final=True))  # may come after the reply

        def over(quiet):
            agent.last_event_t = agent.last_work_t = s.clock.now() - quiet
            agent.playing_until = float("-inf")
            return agent.idle_under(IdleRules())

        try:
            await hear("Jarvis.", silence)
            s.emit_media.assert_not_awaited()
            assert not over(6) and over(12.5)
            await hear("What time is it?", "Ten past six.")
            assert b"".join(c.args[1] for c in s.emit_media.await_args_list) == b"first second"
            await hear("mumble", "NOTHING_LEFT")
            assert over(4.5)  # already answered: it closes as soon as before
        finally:
            ended.set()
            await s.close()

    asyncio.run(go())


def test_the_model_is_told_what_the_user_calls_it(monkeypatch):
    async def go():
        s, agent, _, ended = await helped_agent(monkeypatch)
        try:
            agent.does, agent.name = True, wake_name(" Джарвис ")
            agent.backend.connect = AsyncMock()
            await agent.start()
            assert "The user calls you 'Джарвис'." in agent.backend.connect.await_args.args[0]
        finally:
            ended.set()
            await s.close()

    asyncio.run(go())
    for bad in ("a\nb", "x" * 41, 7):
        with pytest.raises(ValueError):
            wake_name(bad)


async def finished_work(monkeypatch, before_end=None):
    """The executor has just finished "open mail" for the voice model."""
    s, agent, _, ended = await helped_agent(monkeypatch)
    agent.does = agent.speak = True
    agent.backend.send_text, agent.backend.tell = AsyncMock(), AsyncMock()
    s.emit_media, s.emit = AsyncMock(), AsyncMock()
    s.describe = lambda task: {"title": "Open mail", "state": "done", "notes": ["Mail is open."]}
    await agent._tool(LiveEvent("tool_call", name="do", call_id="1", args={"request": "open mail"}))
    agent.reply_due = False  # its short answer to the hand-over is over
    if before_end is not None:
        await before_end(agent)
    ended.set()
    await until(lambda: agent.backend.send_text.await_count or agent.backend.tell.await_count)
    return s, agent


def shown(s):
    return [c.kwargs["text"] for c in s.emit.await_args_list if c.args[0] == "live.transcript" and c.kwargs["final"]]


async def talk(agent):
    await agent._on_event(LiveEvent("activity", active=True))


def test_the_result_is_shown_at_once_and_kept_once(monkeypatch):
    async def go():
        s, agent = await finished_work(monkeypatch)
        try:
            assert shown(s) == ["Mail is open."]  # before the model has said a word
            s.tasks.note_for = kept = Mock()
            await agent._on_event(LiveEvent("transcript_out", text="Mail is open."))
            await agent._on_event(LiveEvent("audio_out", audio=b"voice"))
            assert s.emit_media.await_count == 1  # heard while it is still being written
            await agent._on_event(LiveEvent("turn_complete"))
            kept.assert_not_called()  # the executor's own note is in History
        finally:
            await s.close()

    asyncio.run(go())


@pytest.mark.parametrize("still_talking", [True, False])
def test_an_old_result_is_not_told_to_a_user_who_talks_already(monkeypatch, still_talking):
    async def speaks(agent):
        await talk(agent)
        if not still_talking:  # its answer is due
            await agent._on_event(LiveEvent("activity", active=False))

    async def go():
        s, agent = await finished_work(monkeypatch, speaks)
        try:
            agent.backend.send_text.assert_not_awaited()
            assert "Mail is open." in agent.backend.tell.await_args.args[0] and shown(s) == []
        finally:
            await s.close()

    asyncio.run(go())


def test_a_result_on_its_way_is_dropped_when_the_user_speaks_and_the_next_reply_is_heard(monkeypatch):
    async def go():
        s, agent = await finished_work(monkeypatch)
        try:
            await talk(agent)
            await agent._on_event(LiveEvent("activity", active=False))
            await agent._on_event(LiveEvent("transcript_out", text="Mail is"))
            await agent._on_event(LiveEvent("audio_out", audio=b"old"))
            await agent._on_event(LiveEvent("turn_complete"))
            s.emit_media.assert_not_awaited()
            assert agent.reply_due
            await agent._on_event(LiveEvent("transcript_out", text="It is six."))
            await agent._on_event(LiveEvent("audio_out", audio=b"new"))
            await agent._on_event(LiveEvent("turn_complete"))
            assert [c.args[1] for c in s.emit_media.await_args_list] == [b"new"]
            assert shown(s) == ["Mail is open.", "It is six."]
        finally:
            await s.close()

    asyncio.run(go())


def test_a_late_answer_to_the_hand_over_is_not_heard_before_the_result(monkeypatch):
    async def go():
        s, agent, _, ended = await helped_agent(monkeypatch)
        agent.does = agent.speak = True
        agent.backend.send_text, s.emit_media = AsyncMock(), AsyncMock()
        try:
            await agent._tool(LiveEvent("tool_call", name="do", call_id="1", args={"request": "open mail"}))
            agent.reply_due = True
            ended.set()
            await asyncio.sleep(0.05)
            await agent._on_event(LiveEvent("transcript_out", text="On it."))
            await agent._on_event(LiveEvent("audio_out", audio=b"early"))
            await agent._on_event(LiveEvent("turn_complete"))
            await until(lambda: agent.backend.send_text.await_count)
            s.emit_media.assert_not_awaited()
        finally:
            await s.close()

    asyncio.run(go())


def test_a_result_the_model_never_said_does_not_swallow_the_next_answer(monkeypatch):
    async def go():
        s, agent = await finished_work(monkeypatch)
        try:
            await talk(agent)
            await agent._on_event(LiveEvent("activity", active=False))
            await agent._on_event(LiveEvent("transcript_in", text="What time is it?", final=True))
            await agent._on_event(LiveEvent("transcript_out", text="It is six."))
            await agent._on_event(LiveEvent("audio_out", audio=b"new"))
            await agent._on_event(LiveEvent("turn_complete"))
            assert [c.args[1] for c in s.emit_media.await_args_list] == [b"new"] and shown(s)[-1] == "It is six."
        finally:
            await s.close()

    asyncio.run(go())


@pytest.mark.parametrize(
    "line, keys",
    [
        ('type "site.org\\n"', ['type "site.org"', "press return"]),
        ('type #1 "site.org\\n"', ['type "site.org"', "press return"]),
        ('type "one\\ntwo\\n"', ['type "one\\ntwo\\n"']),  # several lines: nobody asked for a Return key
        ('type "\\n"', ['type "\\n"']),
    ],
)
def test_a_line_break_at_the_end_of_one_line_is_the_return_key(monkeypatch, line, keys):
    s, _, sent, _ = session(monkeypatch, [[line], ['done "opened"']], [FIELD])
    run(s, "look it up")
    assert [x for x in sent if not x.startswith("click")] == keys
