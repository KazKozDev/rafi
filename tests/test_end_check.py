"""A second look before "done", and a deletion question that says what goes."""

import asyncio

import pytest

from rafi.live.hands import RealtimeHands
from rafi.providers.base import ProviderError
from rafi.server import end_check
from rafi.types import Frame
from test_realtime_hands import DONE, FakeBackend, call
from test_stream_executor import FIELD, run, session

ROW = dict(role="AXRow", title="Купить завтра", x=100, y=300, w=200, h=20)
DELETE = dict(role="AXMenuItem", title="Delete", x=100, y=100, w=60, h=20)


class Checker:
    name = "fake:checker"

    def __init__(self, *verdicts):
        self.verdicts, self.asked = list(verdicts), []

    async def stream(self, messages, **options):
        self.asked.append(messages[-1].content)
        verdict = self.verdicts.pop(0)
        if isinstance(verdict, Exception):
            raise verdict
        yield f"EXPECTED: a\nSCREEN: b\nUNASKED: none\nWRONG: {verdict}"


def realtime(monkeypatch, replies, elements, checker):
    s, _, sent, asked = session(monkeypatch, [["press #1"]], elements)
    s.cfg.live_executor = "realtime"
    backend = FakeBackend(*[[*reply, DONE] for reply in replies])
    monkeypatch.setattr(s, "_hands", lambda: RealtimeHands(backend))
    monkeypatch.setattr("rafi.server.session.get_provider", lambda *_: checker)
    return s, backend, sent, asked


@pytest.mark.parametrize(
    ("verdict", "wrong"),
    [
        ("none", ""),
        ("None.", ""),
        ("нет", ""),
        ("the row is still there", "the row is still there"),
        (ProviderError("x"), ""),
    ],
)
def test_only_a_stated_difference_counts(verdict, wrong):
    look = end_check.what_is_wrong(Checker(verdict), "t", ["s"], "r", Frame(b"", 1, 1, 0.0), [])
    assert asyncio.run(look) == wrong


def test_a_wrong_result_goes_back_to_the_model_with_the_reason(monkeypatch):
    checker = Checker("the field shows rafi testhello", "none")
    typed, done = call("type", text="hello", n=1), call("done", text="[done] ok")
    s, backend, sent, _ = realtime(
        monkeypatch, [[typed], [done], [call("key", keys="escape")], [done]], [FIELD], checker
    )
    told = run(s, "put hello into the empty field")
    contexts = [text for kind, text in backend.sent if kind == "text"]
    assert "rafi testhello" in contexts[2] and told["state"] == "done" and len(checker.asked) == 2
    assert "Task: put hello" in checker.asked[0] and "hello" in checker.asked[0].split("Steps:")[1]


def test_the_second_look_objects_a_limited_number_of_times(monkeypatch):
    checker = Checker(*["wrong"] * 5)
    replies = [[call("type", text="hello", n=1)], *[[call("done", text="ok")]] * 5]
    s, *_ = realtime(monkeypatch, replies, [FIELD], checker)
    assert (
        run(s, "put hello into the empty field")["state"] == "done" and len(checker.asked) == end_check.MAX_OBJECTIONS
    )


def test_an_answer_without_work_is_not_checked(monkeypatch):
    checker = Checker()
    s, *_ = realtime(monkeypatch, [[call("done", text="Привет!")]], [], checker)
    assert run(s, "привет")["state"] == "done" and not checker.asked


@pytest.mark.parametrize("by_place", [False, True])
def test_the_question_names_what_is_deleted(monkeypatch, by_place):
    s, backend, _, asked = realtime(monkeypatch, [], [DELETE, ROW], Checker("none"))
    s.cfg.stt_language = "ru"
    s.confirmations = False
    size = s.ring.newest()
    place = [round(200 * 1000 / size.width), round(310 * 1000 / size.height)]
    choose = call("click", point=place, button="right") if by_place else call("press", n=2)
    backend.replies = [[choose, DONE], [call("press", n=1), DONE], [call("done", text="ok"), DONE]]
    run(s, "удали заметку")
    (question,) = asked
    assert question["summary"].startswith('Удалить? Сейчас нажму: menuitem "Delete"')
    assert "Купить завтра" in question["summary"]


def test_the_question_keeps_the_words_of_the_dialog(monkeypatch):
    ok = dict(role="AXButton", title="OK", dialog="Delete Report 12?", x=100, y=100, w=60, h=20)
    replies = [[call("press", n=1)], [call("done", text="ok")]]
    s, _, _, asked = realtime(monkeypatch, replies, [ok], Checker("none"))
    run(s, "убери отчёт")
    assert "Delete Report 12?" in asked[0]["summary"] and "OK" in asked[0]["summary"]


def test_a_correction_ends_the_look(monkeypatch):
    class Slow(Checker):
        async def stream(self, messages, **options):
            if self.asked:
                async for part in super().stream(messages):
                    yield part
                return
            self.asked.append("first")
            s.planning.steer("нет, другое")
            await asyncio.sleep(30)
            yield ""

    done = call("done", text="ok")
    s, backend, *_ = realtime(monkeypatch, [[call("type", text="a", n=1)], [done], [done]], [FIELD], Slow("none"))
    run(s, "put a into the empty field")
    assert "нет, другое" in [text for kind, text in backend.sent if kind == "text"][2]
