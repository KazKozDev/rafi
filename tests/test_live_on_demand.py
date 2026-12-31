"""Live opened for one request: typed text goes to the Live model, Live closes
by itself when the request is done, and the next session knows what was said."""

import asyncio
import json
from unittest.mock import AsyncMock, Mock

import pytest
from test_live import jpeg, local_session

from rafi.config import load_config
from rafi.live import IdleRules, LiveLog, make_backend, make_grounder
from rafi.live.agent import ALL_DONE
from rafi.live.base import LiveEvent
from rafi.live.conversation import is_idle, on_topic
from rafi.live.fake import FakeLiveBackend
from rafi.live.qwen import QwenOmniBackend
from rafi.server.session import voice_name
from rafi.types import Frame

FAST = IdleRules(after_reply_s=0.3, unused_s=0.6, stuck_s=5)
OPTIONS = {"provider": None, "autoClose": True}


def events(s, kind):
    return [c.kwargs for c in s.emit.await_args_list if c.args[0] == kind]


def typed(text, live=OPTIONS, **more):
    data = {"text": text, **more}
    if live is not None:
        data["live"] = live
    return json.dumps({"type": "input.text.append", "data": data})


def watched_session(monkeypatch):
    """A session whose planner start is recorded, not run."""
    s, _ = local_session()
    s.emit = AsyncMock(wraps=s.emit)
    s.start = AsyncMock()
    monkeypatch.setattr("rafi.live.IdleRules", lambda: FAST)
    return s


async def until(check, timeout=4):
    async with asyncio.timeout(timeout):
        while not check():
            await asyncio.sleep(0.02)


# ---------------------------------------------------------------- when it is over
@pytest.mark.parametrize(
    "state, quiet, over",
    [
        (dict(used=True, waiting=False, busy=False), 4.1, True),
        (dict(used=True, waiting=False, busy=False), 3.0, False),
        (dict(used=False, waiting=False, busy=False), 4.1, False),
        (dict(used=False, waiting=False, busy=False), 12.1, True),
        (dict(used=True, waiting=True, busy=False), 20.0, False),
        (dict(used=True, waiting=True, busy=False), 46.0, True),
        (dict(used=True, waiting=False, busy=True), 999.0, False),
    ],
)
def test_live_is_over_only_when_nothing_is_going_on(state, quiet, over):
    assert is_idle(IdleRules(), 1000.0, last_event=1000.0 - quiet, last_work=1000.0 - min(quiet, 50), **state) is over


@pytest.mark.parametrize(
    "no_work, waiting, over", [(59, False, False), (61, False, True), (61, True, False), (121, True, True)]
)
def test_talk_nearby_does_not_keep_live_open(no_work, waiting, over):
    state = dict(last_event=1000.0, last_work=1000.0 - no_work, used=True, waiting=waiting)
    assert is_idle(IdleRules(), 1000.0, busy=False, **state) is over
    assert not is_idle(IdleRules(), 1000.0, busy=True, **state)


def test_live_does_not_close_between_an_action_and_its_reply(monkeypatch):
    async def run():
        s = watched_session(monkeypatch)
        await s.live_start(auto_close=True)
        agent = s.live
        try:
            await agent._on_event(LiveEvent("activity", active=True))
            await agent._on_event(LiveEvent("activity", active=False))
            await agent._on_event(LiveEvent("tool_call", call_id="a", name="act", args={"lines": ["press enter"]}))
            await agent._on_event(LiveEvent("turn_complete"))  # Qwen ends the response before the tool ran
            await until(lambda: agent.backend.results)
            await asyncio.sleep(1.0)  # over FAST's quiet time, but a reply is due
            assert s.live is agent
            await agent._on_event(LiveEvent("turn_complete"))
            await until(lambda: s.live is None)
            await until(lambda: events(s, "live.state")[-1]["on"] is False)
            assert events(s, "live.state")[-1]["reason"] == "idle"
        finally:
            await s.close()

    asyncio.run(run())


def test_live_stays_open_for_a_client_that_did_not_ask_to_close_it(monkeypatch):
    async def run():
        s = watched_session(monkeypatch)
        await s.live_start()
        try:
            await asyncio.sleep(1.2)
            assert s.live is not None
        finally:
            await s.close()

    asyncio.run(run())


# ---------------------------------------------------------------- typed requests
def test_typed_text_opens_live_and_is_listed_as_a_finished_task(monkeypatch):
    async def run():
        s = watched_session(monkeypatch)
        send = AsyncMock(wraps=FakeLiveBackend.send_text)
        monkeypatch.setattr(FakeLiveBackend, "send_text", lambda self, text: send(self, text))
        try:
            await s.receive(typed("what is on my screen"))
            s.start.assert_not_awaited()
            await until(lambda: send.await_args)
            assert send.await_args.args[1] == "what is on my screen"
            await until(lambda: s.live is None)
            await until(lambda: [e["state"] for e in events(s, "task.updated")][-1:] == ["done"])
            last = events(s, "task.updated")[-1]
            assert (last["title"], last["state"], last["origin"]) == ("what is on my screen", "done", "user")
        finally:
            await s.close()

    asyncio.run(run())


@pytest.mark.parametrize(
    "message",
    [
        typed("scroll down"),  # instant: free and faster than any model
        typed("find the invoice", live=None),  # Live is off and was not asked for
        typed("find the invoice", replay=True),  # History's replay may be model text
    ],
)
def test_other_typed_requests_keep_going_to_start(monkeypatch, message):
    async def run():
        s = watched_session(monkeypatch)
        s.owner = True
        try:
            await s.receive(message)
            s.start.assert_awaited_once()
            assert s.live is None
        finally:
            await s.close()

    asyncio.run(run())


def test_a_live_that_does_not_connect_leaves_the_request_to_the_planner(monkeypatch):
    async def run():
        s = watched_session(monkeypatch)
        monkeypatch.setattr(FakeLiveBackend, "connect", AsyncMock(side_effect=OSError("offline")))
        try:
            await s.receive(typed("find the invoice"))
            s.start.assert_awaited_once_with("find the invoice", user=True)
        finally:
            await s.close()

    asyncio.run(run())


def test_live_opened_by_text_closes_once_answered_unless_the_voice_joins(monkeypatch):
    async def run(voice):
        s = watched_session(monkeypatch)
        monkeypatch.setattr("rafi.live.IdleRules", IdleRules)  # the voice rules: 4 s and more
        monkeypatch.setattr(FakeLiveBackend, "send_text", AsyncMock())
        try:
            await s.receive(typed("what is this"))
            agent = s.live
            if voice:
                await s.receive(json.dumps({"type": "live.start", "data": {"autoClose": True}}))
                assert s.live is agent and [e["on"] for e in events(s, "live.state")] == [True, True]
            await until(lambda: agent.reply_due)
            await asyncio.sleep(1.3)
            assert s.live is agent  # not answered yet
            await agent._on_event(LiveEvent("turn_complete"))
            await asyncio.sleep(1.8)
            assert (s.live is agent) is voice
        finally:
            await s.close()

    async def both():
        await asyncio.gather(run(False), run(True))

    asyncio.run(both())


def test_a_screen_that_arrives_after_the_request_still_goes_with_it(monkeypatch):
    async def run():
        s = watched_session(monkeypatch)
        sent = []
        monkeypatch.setattr(
            FakeLiveBackend, "send_typed", AsyncMock(side_effect=lambda t, f: sent.append(f)), raising=False
        )
        try:
            await asyncio.wait_for(s.receive(typed("what is this")), 1)  # the receive loop is free again
            s.ring.push(Frame(jpeg(), 1280, 831, s.clock.now()))
            await until(lambda: sent)
            assert sent[0] is not None
        finally:
            await s.close()

    asyncio.run(run())


def test_the_planner_takes_a_typed_request_live_fails_on(monkeypatch):
    async def run():
        s = watched_session(monkeypatch)
        monkeypatch.setattr(FakeLiveBackend, "send_text", AsyncMock(side_effect=OSError("gone")))
        try:
            await s.receive(typed("find the invoice"))
            await until(lambda: s.start.await_count)
            s.start.assert_awaited_once_with("find the invoice", user=True)
            assert s.live is None
        finally:
            await s.close()

    asyncio.run(run())


def test_a_request_done_without_live_is_known_to_the_next_session(monkeypatch):
    async def run():
        s, _ = local_session()
        try:
            await s.receive(typed("scroll down"))
            await s.job
            lines = s.live_log.lines()
            assert lines[0] == "user: scroll down" and lines[1].startswith(("Rafi: (done)", "Rafi: (stopped)"))
        finally:
            await s.close()

    asyncio.run(run())


# ---------------------------------------------------------------- Qwen's screen
def sent_types(ws):
    out = []
    for call in ws.send.await_args_list:
        m = json.loads(call.args[0])
        kind = m["type"]
        if kind == "session.update":
            kind += ":vad" if m["session"]["turn_detection"] else ":off"
        out.append(kind)
    return out


SCREEN = [
    "session.update:off",
    "input_audio_buffer.clear",
    "input_audio_buffer.append",
    "input_image_buffer.append",
    "input_audio_buffer.commit",
    "session.update:vad",
]


def test_qwen_shows_the_screen_with_typed_text_and_after_an_action():
    async def run():
        b = QwenOmniBackend("qwen3.8-omni-flash-realtime", api_key="test")
        b._ws = Mock(send=AsyncMock())
        frame = Frame(jpeg(), 1280, 831, 0)
        await b.send_typed("open it", frame)
        assert sent_types(b._ws) == [*SCREEN, "conversation.item.create", "response.create"]
        b._ws.send.reset_mock()
        # The result first: before it, the model answers without seeing the image.
        b._open_calls = frozenset({"c1"})
        await b.send_tool_result("c1", "act", {"ok": True}, frame=frame)
        assert sent_types(b._ws) == ["conversation.item.create", *SCREEN, "response.create"]
        b._ws.send.reset_mock()
        b._speaking = True  # frames go with the speech; do not cut it
        await b.send_screen(frame)
        assert sent_types(b._ws) == []

    asyncio.run(run())


def test_the_microphone_waits_while_the_screen_is_sent():
    async def run():
        b = QwenOmniBackend("qwen3.8-omni-flash-realtime", api_key="test")

        async def slow(_):
            await asyncio.sleep(0)

        b._ws = Mock(send=AsyncMock(side_effect=slow))
        await asyncio.gather(b.send_screen(Frame(jpeg(), 1280, 831, 0)), b.send_audio(b"\1\0" * 480, 24_000))
        assert sent_types(b._ws) == [*SCREEN, "input_audio_buffer.append"]

    asyncio.run(run())


def test_the_silent_turn_with_the_screen_is_not_something_the_user_said(monkeypatch):
    async def run():
        s = watched_session(monkeypatch)
        await s.live_start()
        try:
            await s.live._on_event(LiveEvent("transcript_in", text="", final=True))
            assert events(s, "live.transcript") == [] and not s.live.used
        finally:
            await s.close()

    asyncio.run(run())


# ---------------------------------------------------------------- the next session
def test_the_log_forgets_old_lines_and_says_not_to_repeat():
    now = [0.0]
    log = LiveLog(lambda: now[0])
    assert log.prompt() == ""
    log.add("user", "open\nTelegram")
    now[0] = 600.0
    log.add("Rafi did", 'open "Telegram" (ok)')
    assert log.lines() == ["user: open Telegram", 'Rafi did: open "Telegram" (ok)']
    assert "never repeat" in log.prompt()
    now[0] = 1000.0
    assert log.lines() == ['Rafi did: open "Telegram" (ok)']


def test_a_new_session_is_told_what_the_last_one_did(monkeypatch):
    async def run():
        s = watched_session(monkeypatch)
        try:
            await s.live_start()
            await s.live._on_event(LiveEvent("transcript_in", text="open Telegram", final=True))
            await s.live_stop()
            await s.live_start()
            assert "user: open Telegram" in s.live.backend.system
            await s.receive(json.dumps({"type": "memory.set", "data": {"text": ""}}))
            assert s.live_log.lines() == []
        finally:
            await s.close()

    asyncio.run(run())


# ---------------------------------------------------------------- follow-ups
class Judge:
    def __init__(self, probability=None, error=None):
        self.probability, self.error, self.seen = probability, error, []

    async def decide(self, questions, *, text="", images=(), state=None):
        self.seen.append((text, state, images))
        if self.error:
            raise self.error
        return [Mock(probability=self.probability)]


@pytest.mark.parametrize("judge, meant", [(Judge(0.95), True), (Judge(0.1), False), (Judge(error=OSError()), False)])
def test_a_follow_up_is_judged_as_text_only(monkeypatch, judge, meant):
    async def run():
        s = watched_session(monkeypatch)
        s.cfg.provider = "dashscope:qwen3.8-omni-flash"
        monkeypatch.setattr("rafi.server.session.get_decider", lambda spec, cfg: judge)
        s.live_log.add("user", "open Telegram")
        try:
            await s.receive(json.dumps({"type": "live.topic", "data": {"id": "h1", "text": "now close it"}}))
            await until(lambda: events(s, "live.topic.answer"))
            assert events(s, "live.topic.answer") == [{"id": "h1", "on_topic": meant}]
            assert judge.seen == [("now close it", {"recent": ["user: open Telegram"]}, ())]
        finally:
            await s.close()

    asyncio.run(run())


def test_topic_needs_an_answer():
    decider = Mock(decide=AsyncMock(return_value=[]))
    assert asyncio.run(on_topic(decider, "hello", [])) is False


# ---------------------------------------------------------------- finishing the whole request
async def working_agent(monkeypatch, *, decider="local"):
    """An agent on a backend that is asked to compare its work with the screen."""
    s = watched_session(monkeypatch)
    s.cfg.decider = decider
    monkeypatch.setattr(FakeLiveBackend, "reviews", True, raising=False)
    monkeypatch.setattr(FakeLiveBackend, "response_per_result", True, raising=False)
    sent = AsyncMock()
    monkeypatch.setattr(FakeLiveBackend, "send_text", sent)
    await s.live_start()
    return s, s.live, sent


def said(s):
    return [e["text"] for e in events(s, "live.transcript") if e["role"] == "agent" and e["final"]]


async def reply(agent, text):
    await agent._on_event(LiveEvent("transcript_out", text=text))
    await agent._on_event(LiveEvent("turn_complete"))


async def act(agent, call_id, line):
    await agent._on_event(LiveEvent("tool_call", call_id=call_id, name="act", args={"lines": [line]}))
    await agent._on_event(LiveEvent("turn_complete"))
    await until(lambda: not agent.tasks)


def test_a_model_that_stops_is_shown_the_request_and_what_really_ran(monkeypatch):
    async def run():
        s, agent, sent = await working_agent(monkeypatch)
        try:
            await agent.typed("find mum and write to her")
            await act(agent, "1", "press enter")
            assert sent.await_count == 1 and agent.reply_due  # its own result goes on; no review yet
            await reply(agent, "Now I will write to her.")
            await until(lambda: sent.await_count == 2)
            note = sent.await_args.args[0]
            assert "find mum and write to her" in note and "press enter" in note
            assert agent.reply_due  # Live stays open for the answer
            await act(agent, "2", 'type "hi"')
            await reply(agent, "Written.")
            await until(lambda: sent.await_count == 3)
            await reply(agent, ALL_DONE)
            await asyncio.sleep(0.05)
            assert sent.await_count == 3 and not agent.reply_due
            assert said(s) == ["Written."]  # once, after the review; the mark is not for the user
        finally:
            await s.close()

    asyncio.run(run())


def test_lines_after_a_failed_one_are_named_as_never_run(monkeypatch):
    async def run():
        s, agent, sent = await working_agent(monkeypatch)
        s.live_act = AsyncMock(return_value=['type "bitcoin price" (error: type_unverified)'])
        try:
            await agent.typed("search for the bitcoin price")
            result = await agent.tool_act(['type "bitcoin price"', "press enter", "wait 2000"])
            assert not result["ok"] and result["not_run"] == ["press enter", "wait 2000"]
            assert "look at the screen" in result["error"]
            agent._note_act(result)
            await reply(agent, "I searched for it.")
            await until(lambda: sent.await_count == 2)
            assert "NEVER RAN: press enter" in sent.await_args.args[0]
        finally:
            await s.close()

    asyncio.run(run())


def test_a_failed_action_is_named_in_the_review_and_ends_in_giving_up(monkeypatch):
    async def run():
        s, agent, sent = await working_agent(monkeypatch)
        s.live_stop = AsyncMock(wraps=s.live_stop)
        agent.resolver.find = AsyncMock(return_value=None)
        agent.resolver.seen = [{"title": "Diman"}, {"label": "Send"}, {"title": "Diman"}, {"id": "x1"}]
        try:
            await agent.typed("write to Dima")
            for n in range(8):
                await act(agent, str(n), 'click @"Dima"')
            assert "Elements on screen: Diman, Send" in agent.record[-1]
            assert "8 actions failed in a row" in agent._answered["7"]["error"]
            await until(lambda: s.live is None)
            assert "could not find 'Dima'" in events(s, "error")[-1]["message"]
        finally:
            await s.close()

    asyncio.run(run())


def test_a_pause_in_the_sentence_does_not_lose_its_first_half(monkeypatch):
    async def run():
        s, agent, _ = await working_agent(monkeypatch)

        async def say(text):
            await agent._on_event(LiveEvent("activity", active=True))
            await agent._on_event(LiveEvent("activity", active=False))
            await agent._on_event(LiveEvent("transcript_in", text=text, final=True))

        try:
            await say("open Telegram")
            await say("and find mum")
            assert agent.request == "open Telegram and find mum"
            agent.acted = False
            await reply(agent, "Here she is.")
            await say("what time is it")
            assert agent.request == "what time is it"
        finally:
            await s.close()

    asyncio.run(run())


def test_a_forgotten_at_sign_still_clicks(monkeypatch):
    async def run():
        s, agent, _ = await working_agent(monkeypatch)
        try:
            good, _ = await agent._resolve_line('click @"Search button"')
            assert good and (await agent._resolve_line('click "Search button"'))[0] == good
            assert await agent._resolve_line('type "a "b""') == ('type "a "b""', None)
            assert 'click @"target"' in (await agent._resolve_line("I will click it"))[1]
        finally:
            await s.close()

    asyncio.run(run())


@pytest.mark.parametrize("name, offered", [("local", False), ("jev", True)])
def test_the_offline_checker_that_sees_nothing_is_not_offered(monkeypatch, name, offered):
    async def run():
        s, agent, _ = await working_agent(monkeypatch)
        agent.decider = Mock()
        agent.decider.name = name
        agent.backend.connect = AsyncMock()
        try:
            await agent.start()
            prompt, tools = agent.backend.connect.await_args.args
            assert ("check" in [t.name for t in tools]) is offered and ("- check(" in prompt) is offered
        finally:
            await s.close()

    asyncio.run(run())


def test_qwen_waits_for_the_end_of_the_sentence():
    assert QwenOmniBackend("m", api_key="k", silence_ms=300)._vad()["silence_duration_ms"] == 700
    assert QwenOmniBackend("m", api_key="k", silence_ms=900)._vad()["silence_duration_ms"] == 900


@pytest.mark.parametrize(
    "setting, live, found",
    [
        ("", "qwen:qwen3.8-omni-flash-realtime", "dashscope:qwen3.8-omni-flash"),
        ("gemini-computer-use:g", "qwen:qwen3.8-omni-flash-realtime", "dashscope:qwen3.8-omni-flash"),  # no key
        ("none", "qwen:qwen3.8-omni-flash-realtime", None),
        ("", "gemini-live:gemini-live-1", None),  # Qwen's company gets no screen there
    ],
)
def test_the_screen_is_searched_only_by_a_company_that_already_sees_it(monkeypatch, setting, live, found):
    def grounder(spec, cfg):
        if spec.startswith("gemini"):
            raise ValueError("no key")
        return spec

    monkeypatch.setattr("rafi.live.ProviderGrounder", grounder)
    assert make_grounder(Mock(grounder=setting), live) == found


@pytest.mark.parametrize("limit", [262_144 - 1_024, 60_000])
def test_a_busy_screen_is_fitted_to_the_size_the_server_accepts(limit):
    from io import BytesIO

    from PIL import Image

    from rafi.live.qwen import fitted
    from rafi.types import Frame

    noise = Image.effect_noise((1280, 720), 90).convert("RGB")
    out = BytesIO()
    noise.save(out, "JPEG", quality=90)
    busy = Frame(out.getvalue(), 1280, 720, 0.0)
    assert len(busy.b64()) > 262_144
    assert 0 < len(fitted(busy, limit)) <= limit
    small = Image.new("RGB", (64, 64))
    out = BytesIO()
    small.save(out, "JPEG")
    plain = Frame(out.getvalue(), 64, 64, 0.0)
    assert fitted(plain) == plain.b64()


def test_after_a_click_that_did_nothing_the_picture_decides():
    from rafi.live.resolve import Resolver
    from rafi.types import Frame

    hidden = {"role": "AXButton", "title": "Search", "x": 548, "y": 70, "w": 20, "h": 20}

    class Eyes:
        name = "eyes"

        async def locate(self, target, frame):
            return 735, 91

    async def ax():
        return [hidden]

    async def main():
        r = Resolver(ax, Eyes(), lambda: Frame(b"", 1116, 808, 0.0))
        first = await r.find("search button")
        assert (first.x, first.y) == (558, 80)
        r.note_click(558, 80, worked=False)
        again = await r.find("search button")
        assert (again.x, again.y) == (735, 91)
        r.note_click(735, 91, worked=True)
        assert (await r.find("search button")).via == "ax"

    asyncio.run(main())


def test_the_model_is_shown_the_loaded_page_not_its_loading(monkeypatch):
    import time as clock
    from io import BytesIO
    from types import SimpleNamespace

    from PIL import Image

    from rafi.live import agent as live_agent
    from rafi.types import Frame

    for name, value in (("STEP", 0.01), ("STILL", 0.1), ("REST", 0.05), ("MAX", 0.5)):
        monkeypatch.setattr(live_agent, f"SETTLE_{name}_S", value)

    def page(shade):
        out = BytesIO()
        Image.new("L", (160, 90), shade).convert("RGB").save(out, "JPEG")
        return Frame(out.getvalue(), 160, 90, 0.0)

    async def settle_time(shade_at):
        start = clock.monotonic()
        agent = live_agent.LiveAgent.__new__(live_agent.LiveAgent)
        agent.s = SimpleNamespace(ring=SimpleNamespace(newest=lambda: page(shade_at(clock.monotonic() - start))))
        await agent._settled()
        return clock.monotonic() - start

    async def main():
        assert 0.08 <= await settle_time(lambda t: 0) < 0.4  # nothing happens
        assert await settle_time(lambda t: 0 if t < 0.06 else 200) >= 0.1  # loads late, then rests
        assert await settle_time(lambda t: 255 * (int(t * 40) % 2)) >= 0.45  # a video: bounded

    asyncio.run(main())


def test_a_result_the_server_no_longer_waits_for_is_told_as_a_note():
    async def run():
        b = QwenOmniBackend("qwen3.8-omni-flash-realtime", api_key="test")
        b._ws = Mock(send=AsyncMock())
        await b.send_tool_result("gone", "act", {"ok": True, "done": ["open"]}, frame=Frame(jpeg(), 1280, 831, 0))
        assert sent_types(b._ws) == ["conversation.item.create"]  # the user's speech gets the answer
        item = json.loads(b._ws.send.await_args.args[0])["item"]
        assert item["type"] == "message" and "open" in item["content"][0]["text"]

    asyncio.run(run())


def test_the_screen_waits_for_speech_the_server_has_not_reported_yet():
    async def run():
        b = QwenOmniBackend("qwen3.8-omni-flash-realtime", api_key="test")
        b._ws = Mock(send=AsyncMock())
        await b.send_audio(b"\x00\x20" * 480, 24_000)
        b._ws.send.reset_mock()
        sending = asyncio.create_task(b.send_screen(Frame(jpeg(), 1280, 831, 0)))
        await asyncio.sleep(0.1)
        b._speaking = True  # the report arrives
        await sending
        assert sent_types(b._ws) == []

    asyncio.run(run())


def test_a_broken_connection_goes_on_with_the_request_twice_at_most(monkeypatch):
    async def run():
        s, agent, sent = await working_agent(monkeypatch)
        try:
            await agent.typed("open Telegram and write to Diman")
            for attempt in (1, 2):
                before = s.live
                await before._on_event(LiveEvent("activity", active=False))
                await s.live_lost(before)
                assert s.live is not None and s.live is not before and s.live.resumes == attempt
                assert "write to Diman" in sent.await_args.args[0]
            await s.live_lost(s.live)
            assert s.live is None
            assert events(s, "live.state")[-1]["error"]
        finally:
            await s.close()

    asyncio.run(run())


def test_a_finished_request_does_not_reconnect(monkeypatch):
    async def run():
        s, agent, _ = await working_agent(monkeypatch)
        try:
            await s.live_lost(agent)
            assert s.live is None
        finally:
            await s.close()

    asyncio.run(run())


def test_a_spoken_request_is_kept_in_history_with_the_answer(monkeypatch):
    async def run():
        s, agent, _ = await working_agent(monkeypatch)
        try:
            await agent._on_event(LiveEvent("transcript_in", text="what is on the screen", final=True))
            assert s.typed_task is None  # nothing done or answered yet
            await reply(agent, "A browser.")
            task = s.typed_task
            assert s.tasks.get(task).title == "what is on the screen"
            assert "A browser." in s.tasks.notes(task)
        finally:
            await s.close()

    asyncio.run(run())


def test_of_several_results_only_the_last_shows_the_screen_and_asks_to_go_on():
    async def run():
        b = QwenOmniBackend("qwen3.8-omni-flash-realtime", api_key="test")
        b._ws = Mock(send=AsyncMock())
        b._open_calls = frozenset({"a", "b"})
        frame = Frame(jpeg(), 1280, 831, 0)
        await b.send_tool_result("a", "act", {"ok": True}, frame=frame)
        assert sent_types(b._ws) == ["conversation.item.create"]
        b._ws.send.reset_mock()
        await b.send_tool_result("b", "act", {"ok": True}, frame=frame)
        assert sent_types(b._ws) == ["conversation.item.create", *SCREEN, "response.create"]

    asyncio.run(run())


def test_qwen_answers_speech_with_its_words_written_out_and_ignores_noise():
    async def run():
        b = QwenOmniBackend("qwen3.8-omni-flash-realtime", api_key="test")
        assert b._vad()["create_response"] is False  # the answer waits for the words
        heard = "conversation.item.input_audio_transcription.completed"
        b._ws = Mock(
            send=AsyncMock(),
            recv=AsyncMock(side_effect=[json.dumps({"type": heard, "transcript": t}) for t in ("", "вбей грамота ру")]),
        )
        events = b.events()
        await anext(events)
        await anext(events)
        assert sent_types(b._ws) == []
        with pytest.raises(RuntimeError):  # the mock has nothing more to say
            await anext(events)
        sent = [json.loads(c.args[0]) for c in b._ws.send.await_args_list]
        assert "вбей грамота ру" in sent[0]["item"]["content"][0]["text"] and sent[1]["type"] == "response.create"

    asyncio.run(run())


def test_a_report_on_finished_work_is_kept_in_history_but_not_shown(monkeypatch):
    async def run():
        s, agent, _ = await working_agent(monkeypatch)
        try:
            await agent.typed("write to mum, then tell me the weather")
            for piece in ("[do", "ne] ", "Отправил."):
                await agent._on_event(LiveEvent("transcript_out", text=piece))
            await agent._on_event(LiveEvent("turn_complete"))
            assert [e for e in events(s, "live.transcript") if e["role"] == "agent"] == []
            assert "Отправил." in s.tasks.notes(s.typed_task)
            await reply(agent, "Сейчас -17.")
            assert said(s) == ["Сейчас -17."]
        finally:
            await s.close()

    asyncio.run(run())


def test_a_request_it_gave_up_on_is_reported_as_stopped(monkeypatch):
    """The app listens for the name again only once no task is active."""

    async def run():
        s, agent, _ = await working_agent(monkeypatch)
        try:
            await agent.typed("open mail")
            await agent._keep("trying")
            assert events(s, "task.updated")[-1]["state"] == "active"
            await agent._give_up()
            assert events(s, "task.updated")[-1]["state"] == "stopped"
        finally:
            await s.close()

    asyncio.run(run())


# ---------------------------------------------------------------- it does not hear itself
@pytest.mark.parametrize("half_duplex", [True, False])
def test_the_microphone_is_silent_while_it_works_or_speaks(monkeypatch, half_duplex):
    loud = b"\x00\x20" * 960

    async def run():
        monkeypatch.setattr(FakeLiveBackend, "half_duplex", half_duplex, raising=False)
        s, agent, _ = await working_agent(monkeypatch)
        agent.echo = None  # as where the canceller is missing
        agent.speak = True
        agent.backend.send_audio = AsyncMock()

        async def heard():
            agent.backend.send_audio.reset_mock()
            agent.feed_audio(loud)
            await until(lambda: agent.backend.send_audio.await_count)
            return any(agent.backend.send_audio.await_args.args[0])

        try:
            assert await heard()
            await agent.typed("open mail")
            assert await heard()  # it only thinks: the user may still finish the sentence
            await act(agent, "1", "press enter")
            assert await heard() is not half_duplex  # between an action and the next
            monkeypatch.setattr(agent, "reviews", 99)
            await agent._on_event(LiveEvent("audio_out", audio=bytes(2 * 24_000)))
            await reply(agent, "Opened.")
            assert not agent.reply_due
            assert await heard() is not half_duplex  # one second of voice still plays
            agent.playing_until = s.clock.now() - 1
            assert await heard()  # done and quiet: it listens again
        finally:
            await s.close()

    asyncio.run(run())


@pytest.mark.parametrize(
    ("text", "spoken"), [("The mail was not sent.", True), (ALL_DONE, False), ("[done] Sent.", False)]
)
def test_a_correction_after_the_review_is_spoken_and_the_mark_is_not(monkeypatch, text, spoken):
    async def run():
        s, agent, _ = await working_agent(monkeypatch)
        agent.speak, s.emit_media = True, AsyncMock()
        try:
            agent.reviewing = agent.reply_due = True
            for audio in (b"ab", b"cd"):
                await agent._on_event(LiveEvent("audio_out", audio=audio))
            s.emit_media.assert_not_awaited()
            await reply(agent, text)
            assert [c.args for c in s.emit_media.await_args_list] == ([(3, b"abcd")] if spoken else [])
            assert agent.review_voice == b""
        finally:
            await s.close()

    asyncio.run(run())


@pytest.mark.parametrize(
    ("again", "acts", "heard"),
    [
        ("The price is on the screen.", False, False),
        ("The price is not on the screen.", False, True),
        ("The price is on the screen.", True, True),  # after another action it is news
    ],
)
def test_the_same_reply_is_not_spoken_twice(monkeypatch, again, acts, heard):
    async def run():
        s, agent, sent = await working_agent(monkeypatch)
        agent.speak, s.emit_media = True, AsyncMock()
        first = "Done, the price is on the screen."
        try:
            await agent.typed("find the price")
            await agent._on_event(LiveEvent("audio_out", audio=b"ab"))
            await reply(agent, first)
            assert sent.await_count == 1  # nothing was done: nothing to review
            if acts:
                await act(agent, "1", "press enter")
            await agent._on_event(LiveEvent("audio_out", audio=b"cd"))
            await reply(agent, again)
            if acts:  # what an action changed is told once it is reviewed
                await until(lambda: sent.await_count == 2)
                assert said(s) == [first]
                await reply(agent, ALL_DONE)
            spoken = [c.args[1] for c in s.emit_media.await_args_list]
            assert spoken == ([b"ab", b"cd"] if heard else [b"ab"])
            assert said(s) == ([first, again] if heard else [first])
        finally:
            await s.close()

    asyncio.run(run())


def test_qwen_keeps_the_chosen_voice_when_only_turn_detection_changes(monkeypatch):
    monkeypatch.setenv("DASHSCOPE_API_KEY", "k")

    async def run():
        backend = make_backend("qwen:qwen3.8-omni-flash-realtime", load_config(), speak=True, voice="Andre")
        backend._send = AsyncMock()
        await backend._turn_detection(None)
        assert backend._send.await_args.args[0]["session"] == {"turn_detection": None, "voice": "Andre"}

    asyncio.run(run())


def test_qwen_never_listens_to_itself():
    assert QwenOmniBackend.half_duplex


def test_the_chosen_voice_reaches_qwen_only_when_it_speaks(monkeypatch):
    monkeypatch.setenv("DASHSCOPE_API_KEY", "k")

    def session(**kw):
        backend = make_backend("qwen:qwen3.8-omni-flash-realtime", load_config(), **kw)
        return backend.session_update("s", [])["session"]

    assert session(speak=True, voice="Andre")["voice"] == "Andre"
    assert "voice" not in session(speak=True)
    assert "voice" not in session(speak=False, voice="Andre")


@pytest.mark.parametrize("bad", [7, "", "x" * 41, "a\nb", "../x"])
def test_a_strange_voice_name_is_refused(bad):
    with pytest.raises(ValueError):
        voice_name(bad)
    assert voice_name(None) is None and voice_name("Andre") == "Andre"


@pytest.mark.parametrize(
    ("review", "heard"),
    [
        (ALL_DONE, ["The news is open."]),
        ("I am a bit nervous, but the news is open now.", ["I am a bit nervous, but the news is open now."]),
    ],
)
def test_work_is_reported_once_even_when_the_review_says_it_in_other_words(monkeypatch, review, heard):
    async def run():
        s, agent, sent = await working_agent(monkeypatch)
        agent.speak, s.emit_media = True, AsyncMock()
        try:
            await agent.typed("find the news")
            await act(agent, "1", "press enter")
            await agent._on_event(LiveEvent("audio_out", audio=b"first"))
            await reply(agent, "The news is open.")
            await until(lambda: sent.await_count == 2)  # the review
            s.emit_media.assert_not_awaited()
            await agent._on_event(LiveEvent("audio_out", audio=b"second"))
            await reply(agent, review)
            assert said(s) == heard
            assert [c.args[1] for c in s.emit_media.await_args_list] == [b"first" if review == ALL_DONE else b"second"]
        finally:
            await s.close()

    asyncio.run(run())


def test_the_answer_is_told_when_the_review_cannot_be_sent(monkeypatch):
    async def run():
        s, agent, sent = await working_agent(monkeypatch)
        try:
            await agent.typed("find the news")
            await act(agent, "1", "press enter")
            sent.side_effect = OSError("gone")
            await reply(agent, "The news is open.")
            await until(lambda: said(s) == ["The news is open."])
        finally:
            await s.close()

    asyncio.run(run())


# ---------------------------------------------------------------- the helper that thinks longer
HELPER = "dashscope:deepseek-v4.1-flash-1214"


async def helped_agent(monkeypatch, *, line="open " + '"Editor"'):
    """An agent with a helper; `act` fails like an app that is not there."""
    s, agent, sent = await working_agent(monkeypatch)
    monkeypatch.setattr(FakeLiveBackend, "planner", HELPER, raising=False)
    s.live_act = AsyncMock(return_value=[f"{line} (error: open_not_found)"])
    s.act_feedback = "no app has that name. Installed apps: Example Editor 2025, Safari."
    task = s.tasks.add("open Editor")
    s.tasks.note("The new file is open.", task.id)
    ended = asyncio.Event()

    async def start(text, **options):
        s.job = asyncio.create_task(ended.wait())
        return {"task_id": task.id, "state": "active"}

    s.start = AsyncMock(side_effect=start)
    return s, agent, sent, ended


def test_a_failed_action_tells_the_model_why_and_what_is_there(monkeypatch):
    async def run():
        s, agent, _, _ = await helped_agent(monkeypatch)
        try:
            result = await agent.tool_act(['open "Editor"', "press enter"])
            assert result["error"].endswith("(error: open_not_found)")
            assert "Example Editor 2025" in result["hint"] and result["not_run"] == ["press enter"]
        finally:
            await s.close()

    asyncio.run(run())


def test_a_model_that_stops_on_a_failure_hands_over_once_and_reports_once(monkeypatch):
    async def run():
        s, agent, sent, ended = await helped_agent(monkeypatch)
        agent.speak, s.emit_media = True, AsyncMock()
        try:
            await agent.typed("open editor and make a new file")
            await act(agent, "1", 'open "Editor"')
            await agent._on_event(LiveEvent("audio_out", audio=b"gave up"))
            await reply(agent, "Editor is not installed.")
            await until(lambda: s.start.await_count == 1)
            options = s.start.await_args.kwargs
            assert s.start.await_args.args == ("open editor and make a new file",)
            assert s.typed_task is not None
            assert options["key"] == s.typed_task  # the same task goes on
            assert options["provider"] == HELPER and "open_not_found" in options["hints"][0]
            await reply(agent, "Still working on it.")
            assert said(s) == [] and agent.reply_due is False and agent.tasks  # Live waits for the helper
            ended.set()
            await until(lambda: "The new file is open." in sent.await_args.args[0])
            assert agent.reply_due and not agent.failures
            await agent._on_event(LiveEvent("audio_out", audio=b"done"))
            await reply(agent, "The new file is open.")
            assert said(s) == ["The new file is open."]
            assert [c.args[1] for c in s.emit_media.await_args_list] == [b"done"]
            await act(agent, "2", 'open "Editor"')
            await reply(agent, "It failed again.")
            await until(lambda: "NOTHING_LEFT" in sent.await_args.args[0])
            assert s.start.await_count == 1  # once per request
        finally:
            await s.close()

    asyncio.run(run())


@pytest.mark.parametrize("outcome", ["denied: risk 1.00 (not confirmed)", "error: click_unverified"])
def test_what_was_refused_or_may_have_worked_is_not_handed_over(monkeypatch, outcome):
    async def run():
        s, agent, sent, _ = await helped_agent(monkeypatch)
        s.live_act = AsyncMock(return_value=[f"click 1 2 ({outcome})"])
        try:
            await agent.typed("press Send")
            await act(agent, "1", "press enter")
            await reply(agent, "Pressed it.")
            await until(lambda: "NOTHING_LEFT" in sent.await_args.args[0])
            s.start.assert_not_awaited()
        finally:
            await s.close()

    asyncio.run(run())


def test_a_helper_that_cannot_start_leaves_the_answer_to_the_model(monkeypatch):
    async def run():
        s, agent, sent, _ = await helped_agent(monkeypatch)
        s.start = AsyncMock(side_effect=ValueError("no key"))
        try:
            await agent.typed("open editor")
            await act(agent, "1", 'open "Editor"')
            await reply(agent, "It is not there.")
            await until(lambda: "NOTHING_LEFT" in sent.await_args.args[0])
            assert not agent.helping
            await reply(agent, "Editor did not open.")
            assert said(s) == ["Editor did not open."]
        finally:
            await s.close()

    asyncio.run(run())


def test_only_qwen_has_a_helper_and_it_stays_with_the_same_company():
    from rafi.live.gemini import GeminiLiveBackend
    from rafi.live.ollama import OllamaLiveBackend
    from rafi.live.qwen import QwenOmniBackend

    assert QwenOmniBackend.planner == HELPER
    assert not hasattr(OllamaLiveBackend, "planner") and not hasattr(GeminiLiveBackend, "planner")


def test_no_time_is_lost_on_a_screen_that_stands_still(monkeypatch):
    from types import SimpleNamespace

    from rafi.capture.ring import FrameRing
    from rafi.live import agent as live_agent

    for name in ("STEP", "STILL", "REST"):
        monkeypatch.setattr(live_agent, f"SETTLE_{name}_S", 0.01)

    async def main():
        ring = FrameRing()
        ring.push(Frame(jpeg(), 1280, 831, 1.0, changed=True))
        agent = live_agent.LiveAgent.__new__(live_agent.LiveAgent)
        agent.s = SimpleNamespace(ring=ring)
        agent.backend = SimpleNamespace(screen_after_act=True)
        agent.last_act_t = 2.0  # no frame came after the action
        for verb in ("click", "wait"):
            agent.last_verb = verb
            async with asyncio.timeout(live_agent.SCREEN_AFTER_ACT_S / 2):
                assert await agent._screen_after("act") is ring.newest()

    asyncio.run(main())


def test_the_user_can_break_in_on_the_voice_when_the_microphone_has_no_echo(monkeypatch):
    async def run():
        monkeypatch.setattr(FakeLiveBackend, "half_duplex", True, raising=False)
        s, agent, _ = await working_agent(monkeypatch)
        agent.speak = True
        try:
            agent.echo = None
            await agent._on_event(LiveEvent("audio_out", audio=bytes(20 * 24_000)))
            assert agent._deaf()
            agent.echo = Mock()  # the canceller's library is installed on macOS only
            agent.reply_due = True  # the model is still making the rest of the voice
            assert not agent._deaf()
            await agent._on_event(LiveEvent("activity", active=True))
            assert agent.playing_until < s.clock.now()
            assert not agent._deaf()  # the whole sentence is heard, not its first word
        finally:
            await s.close()

    asyncio.run(run())
