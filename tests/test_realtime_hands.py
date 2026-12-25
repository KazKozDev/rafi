"""The realtime model as the one that acts: one conversation per task, one call per look."""

import asyncio
import time
from types import SimpleNamespace

import pytest

from rafi.commands import NORM1000, Command, LineParser
from rafi.config import ConfigError, load_config
from rafi.live.base import LiveEvent
from rafi.live.hands import _LINES, HAND_TOOLS, HandsBackend, RealtimeHands, line_of, news
from rafi.providers.base import ProviderError, blip_delay
from rafi.providers.watched import WatchedProvider
from rafi.server.stream import listed_table
from rafi.types import Message
from test_live import local_session
from test_stream_executor import FIELD, SEND, run, session

DONE = LiveEvent("turn_complete")


def call(name, **args):
    return LiveEvent("tool_call", call_id="c1", name=name, args=args)


class FakeBackend:
    name, coordinate_space = "qwen-realtime:test", NORM1000

    def __init__(self, *replies):
        self.replies = [list(r) for r in replies]
        self.sent, self.connects, self.closed = [], 0, 0
        self._queue: list[LiveEvent] = []

    async def connect(self, system, tools):
        self.connects += 1
        self.system, self._queue = system, []

    async def tell(self, text):
        self.sent.append(("text", text))

    async def send_screen(self, frame):
        self.sent.append(("screen", frame))

    async def ask_reply(self):
        self.sent.append(("ask", None))
        self._queue = [*self._queue, *self.replies.pop(0)]

    async def events(self):
        while self._queue:
            ev, self._queue = self._queue[0], self._queue[1:]
            yield ev

    async def close(self):
        self.closed += 1


def look(hands, context="Task: x", frame="picture"):
    async def go():
        return [line async for line in hands.stream([Message("system", "s"), Message("user", context)], images=[frame])]

    return go()


def parsed(line):
    table = listed_table([FIELD, SEND], 1, 1000, 1000)
    parser = LineParser(width=1000, height=1000, space=NORM1000, elements=table)
    return next(iter(parser.feed(line + "\n")), None)


@pytest.mark.parametrize(
    ("name", "args", "verb"),
    [
        ("press", {"n": 2}, "el_press"),
        ("type", {"text": 'say "hi"\\now', "n": 2, "submit": True}, "el_type"),
        ("type", {"text": "2800/3500="}, "type"),
        ("key", {"keys": "cmd+f"}, "press"),
        ("click", {"point": [10, 20], "button": "right"}, "click"),
        ("click", {"point": [10, 20], "times": 2}, "click"),
        ("drag", {"start": [1, 2], "end": [30, 40]}, "drag"),
        ("scroll", {"point": [500, 500], "down": -300}, "scroll"),
        ("open", {"name": "Calculator"}, "open"),
        ("quit", {"name": "Calculator"}, "quit"),
        ("wait", {"ms": 300}, "wait"),
        ("done", {"text": "0,8"}, "done"),
    ],
)
def test_every_tool_is_a_line_the_loop_understands(name, args, verb):
    cmd = parsed(line_of(name, args))
    assert isinstance(cmd, Command) and cmd.verb == verb
    if "text" in args:
        assert cmd.args["text"] == args["text"] + ("\n" if args.get("submit") else "")


def test_every_offered_tool_has_a_line():
    assert {t.name for t in HAND_TOOLS} == set(_LINES)


@pytest.mark.parametrize(
    ("name", "args"), [("press", {}), ("click", {"point": [5]}), ("fly", {}), ("press", {"n": 99})]
)
def test_an_unreadable_call_is_refused_not_guessed(name, args):
    assert not isinstance(parsed(line_of(name, args)), Command)


def test_one_conversation_lasts_the_whole_task_and_calls_are_never_answered():
    backend = FakeBackend([call("press", n=1), DONE], [call("done", text="ok"), DONE])
    hands = RealtimeHands(backend)

    async def go():
        return await look(hands, "Task: x\nHint: long\n#1 a"), await look(hands, "Task: x\nHint: long\n#1 a\nTurn 2")

    first, second = asyncio.run(go())
    assert first == ["press #1\n"] and second == ['done "ok"\n'] and backend.connects == 1
    assert [kind for kind, _ in backend.sent] == ["text", "screen", "ask"] * 2  # nothing else: no call result
    assert backend.sent[3][1] == "#1 a\nTurn 2"  # what it knows already is not said again


def test_only_the_first_call_of_a_reply_runs():
    backend = FakeBackend([call("press", n=1), call("press", n=2), DONE])
    assert asyncio.run(look(RealtimeHands(backend))) == ["press #1\n"]


def test_a_reply_cut_short_is_not_taken_for_the_next_one():
    backend = FakeBackend([call("press", n=1), call("press", n=2), DONE], [call("press", n=3), DONE])
    hands = RealtimeHands(backend)

    async def go():
        reply = hands.stream([Message("user", "Task: x")], images=["one"])
        assert await anext(reply) == "press #1\n"
        await reply.aclose()  # a correction or Stop
        return await look(hands)

    assert asyncio.run(go()) == ["press #3\n"] and backend.connects == 1


def test_a_lost_connection_is_tried_again_with_the_whole_context():
    backend = FakeBackend(
        [call("press", n=1), DONE], [LiveEvent("error", text="Turn queue overflow")], [call("press", n=2), DONE]
    )
    hands = RealtimeHands(backend)

    async def go():
        await look(hands, "Task: x\nTurn 1")
        with pytest.raises(ProviderError) as failed:
            await look(hands, "Task: x\nTurn 2")
        assert blip_delay(failed.value) is not None  # the loop plans that turn once more
        return await look(hands, "Task: x\nTurn 2")

    assert asyncio.run(go()) == ["press #2\n"] and backend.connects == 2
    assert backend.sent[-3][1] == "Task: x\nTurn 2"


def test_words_without_a_call_run_nothing():
    backend = FakeBackend([LiveEvent("transcript_out", text="press #1"), DONE])
    (line,) = asyncio.run(look(RealtimeHands(backend)))
    assert LineParser(width=10, height=10).feed(line) == []


def test_it_works_behind_the_watcher_that_reads_the_first_word_in_another_task():
    hands = RealtimeHands(FakeBackend([call("press", n=1), DONE]))

    async def late(_):
        raise AssertionError("not late")

    assert asyncio.run(look(WatchedProvider(hands, late=late, report=lambda _: None))) == ["press #1\n"]


def test_the_connection_has_no_microphone():
    update = HandsBackend("m", api_key="k").session_update("s", HAND_TOOLS)["session"]
    assert update["turn_detection"] is None and "input_audio_transcription" not in update
    assert [t["name"] for t in update["tools"]] == [t.name for t in HAND_TOOLS]


def test_news_keeps_all_elements_and_only_new_lines():
    before = "Task: x\n#1 [active] x\n#1 button"
    assert news(f"{before}\n#2 link\nFeedback: no", before) == "#1 button\n#2 link\nFeedback: no"


def test_the_setting_puts_the_realtime_model_to_work_and_hangs_up_after(monkeypatch):
    s, _, sent, _ = session(monkeypatch, [["press #1"]], [FIELD])
    s.cfg.live_executor = "realtime"
    backend = FakeBackend(
        [call("type", text="ютуб", n=1, submit=True), DONE], [call("done", text="[done] готово"), DONE]
    )
    monkeypatch.setattr(s, "_hands", lambda: RealtimeHands(backend))
    told = run(s, "вбей там ютуб")
    assert [line.split()[0] for line in sent] == ["click", "type", "press"] and told["state"] == "done"
    assert backend.connects == 1 and backend.closed == 1


def test_a_deletion_still_asks_first(monkeypatch):
    delete = dict(role="AXButton", title="Delete", x=100, y=100, w=60, h=20)
    s, _, _, asked = session(monkeypatch, [["press #1"]], [delete])
    s.cfg.live_executor = "realtime"
    backend = FakeBackend([call("press", n=1), DONE], [call("done", text="ok"), DONE])
    monkeypatch.setattr(s, "_hands", lambda: RealtimeHands(backend))
    run(s, "посмотри на список")
    assert asked


def test_the_setting_is_known_and_a_typo_is_refused(tmp_path):
    path = tmp_path / "config.toml"
    path.write_text('live_executor = "realtime"\n')
    assert load_config(path).live_executor == "realtime"
    path.write_text('live_executor = "real"\n')
    with pytest.raises(ConfigError):
        load_config(path)


def test_a_step_waits_until_the_user_has_finished_speaking():
    backend = FakeBackend([call("press", n=1), DONE])
    speaking, waited = asyncio.Event(), []

    async def heard_out():
        waited.append(len(backend.sent))
        if len(waited) == 2:  # they began while the model was deciding
            await speaking.wait()

    async def go():
        reply = RealtimeHands(backend, heard_out=heard_out).stream([Message("user", "Task: x")], images=["one"])
        first = asyncio.ensure_future(anext(reply))
        await asyncio.sleep(0.05)
        held = not first.done()
        speaking.set()
        return held, await first

    assert asyncio.run(go()) == (True, "press #1\n")
    assert waited == [0, 3]  # before the look, and before the action


def test_talk_without_an_end_holds_the_work_up_once(monkeypatch):
    monkeypatch.setattr("rafi.server.session.HEAR_OUT_S", 0.1)

    async def go():
        s, _ = local_session()
        s.live = SimpleNamespace(user_speaking=True, reply_due=False, spoken=3)
        took = []
        for spoken in (3, 3, 4):
            s.live.spoken = spoken
            start = time.monotonic()
            await s._heard_out()
            took.append(time.monotonic() - start > 0.05)
        s.live = None
        await s._heard_out()  # nobody listens: nothing to wait for
        return took

    assert asyncio.run(go()) == [True, False, True]
