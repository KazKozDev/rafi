"""One action, then a look: the model sees what it did before it decides the
next step. The app's own elements, not pixels, say whether a button is still
there and where typed text went. A deletion always asks the user."""

import asyncio
from io import BytesIO

import pytest
from PIL import Image, ImageDraw

from rafi.commands import parse_line
from rafi.safety.deletion import deletes
from rafi.server import stream
from rafi.types import Frame
from test_stream_executor import run, session

SIZE = (1280, 831)
NEXT = dict(role="AXButton", title="Next", x=600, y=400, w=60, h=40)
OTHER = dict(role="AXButton", title="Other", x=200, y=400, w=60, h=40)
THINKS_S = 1.6  # a place is compared only on a frame older than 1.5 s


def screen(clicks, lit=None):
    """A counter in the corner, two buttons; `lit` is drawn as pressed."""
    image = Image.new("RGB", SIZE, "#444")
    draw = ImageDraw.Draw(image)
    draw.rectangle((20, 20, 20 + 30 * clicks, 60), fill="white")
    for el in (NEXT, OTHER):
        box = (el["x"], el["y"], el["x"] + el["w"], el["y"] + el["h"])
        draw.rectangle(box, fill="#eee" if el is lit else "#888")
    out = BytesIO()
    image.save(out, "JPEG")
    return out.getvalue()


MOVED = {**NEXT, "y": 460}
MENU = dict(role="AXMenuItem", title="Delete", x=590, y=390, w=120, h=60, layer="menu")
FIELD = dict(role="AXTextArea", title="Body", x=300, y=100, w=400, h=300)


def test_every_action_is_followed_by_a_look(monkeypatch):
    turns = [["press #1", "press #2", 'done "ok"'], ["press #2"], ['done "ok"']]
    s, seen, sent, _ = session(monkeypatch, turns, [NEXT, OTHER])
    run(s, "press both")
    assert [line.split()[1] for line in sent] == ["630", "230"]
    assert len(seen) == 3 and "one action, then look" in seen[1][1]


def test_a_line_that_types_and_submits_is_one_action(monkeypatch):
    s, seen, sent, _ = session(
        monkeypatch, [['type #1 "youtube\\n"'], ['done "ok"']], [{**FIELD, "role": "AXSearchField"}]
    )
    run(s, "look it up")
    assert [line.split()[0] for line in sent] == ["click", "type", "press"] and len(seen) == 2


def test_a_held_key_and_what_is_pressed_with_it_are_one_action(monkeypatch):
    s, _, sent, _ = session(
        monkeypatch, [["hold shift", "press #1", "press #2", "release shift"], ['done "ok"']], [NEXT, OTHER]
    )
    run(s, "select both")
    assert [line.split()[0] for line in sent] == ["hold", "click", "click", "release"]


def pressed_after(monkeypatch, listed):
    """The button lights up while the model thinks; the app then lists `listed`."""
    s, seen, sent, _ = session(monkeypatch, [["press #1"], ['done "ok"']], [NEXT, OTHER])
    s.ring.push(Frame(screen(0), *SIZE, s.clock.now()))
    provider = s._planner_model("dashscope:x", False)
    plain = type(provider).stream

    async def slow(self, *a, **k):
        await asyncio.sleep(THINKS_S)
        s.ax_query.return_value = listed
        s.ring.push(Frame(screen(0, NEXT), *SIZE, s.clock.now(), changed=True))
        async for chunk in plain(self, *a, **k):
            yield chunk

    monkeypatch.setattr(type(provider), "stream", slow)
    run(s, "press it")
    return sent, seen


def test_a_button_that_only_looks_different_is_pressed(monkeypatch):
    assert len(pressed_after(monkeypatch, [NEXT, OTHER])[0]) == 1


@pytest.mark.parametrize(
    "now", [[OTHER], [MOVED, OTHER], [{**NEXT, "title": "Delete"}, OTHER], [MENU, NEXT, OTHER], []]
)
def test_a_button_that_is_gone_replaced_or_covered_is_not_pressed(monkeypatch, now):
    sent, seen = pressed_after(monkeypatch, now)
    assert not sent and "the screen changed at that place" in seen[1][1]


def typing(monkeypatch, line, holds):
    """The client sends the text but cannot confirm it; the field holds `holds`."""
    s, seen, sent, _ = session(monkeypatch, [[line], ['done "ok"']], [{**FIELD, "value": holds}])
    plain, unconfirmed = s.request, dict(ok=False, error="type_unverified", at=0.5)

    async def request(key, kind, timeout, **data):
        reply = await plain(key, kind, timeout, **data)
        typed = kind == "computer.commands" and data["cmds"][0]["line"].startswith("type")
        return {**reply, **unconfirmed} if typed else reply

    monkeypatch.setattr(s, "request", request)
    run(s, "write it")
    return [line.split()[0] for line in sent], seen[1][1]


def test_text_the_field_holds_counts_as_typed(monkeypatch):
    sent, told = typing(monkeypatch, 'type "buy milk"', "Buy: buy\u00a0milk")
    assert sent == ["type"] and "No field in the list held" not in told and "type_unverified" not in told


def test_text_no_field_shows_is_not_submitted(monkeypatch):
    sent, told = typing(monkeypatch, 'type "buy milk\\n"', "")
    assert sent == ["type"] and "No field in the list held the text" in told


@pytest.mark.parametrize("yes", [False, True])
def test_a_deletion_asks_also_with_confirmations_off(monkeypatch, yes):
    s, _, sent, asked = session(monkeypatch, [["press cmd+backspace"], ['done "ok"']], [])
    s.confirmations, plain = False, s.request

    async def request(key, kind, timeout, **data):
        if kind == "confirm.request":
            asked.append(data)
            return yes
        return await plain(key, kind, timeout, **data)

    monkeypatch.setattr(s, "request", request)
    run(s, "delete the note")
    assert len(asked) == 1 and len(sent) == (1 if yes else 0)


def test_other_actions_do_not_ask_with_confirmations_off(monkeypatch):
    s, _, sent, asked = session(monkeypatch, [["press #1"], ['done "ok"']], [dict(NEXT, title="Send")])
    s.confirmations = False
    run(s, "send it")
    assert len(sent) == 1 and not asked


@pytest.mark.parametrize(
    "el, yes",
    [
        (dict(role="AXButton", title="Удалить"), True),
        (dict(role="AXMenuItem", title="Move to Trash"), True),
        (dict(role="AXButton", title="OK", dialog="Delete Report 12?"), True),
        (dict(role="AXButton", title="Cancel", dialog="Delete Report 12?"), False),
        (dict(role="AXCell", title="Delete old photos"), False),
        (dict(role="AXButton", title="Recently Deleted"), False),
        (dict(role="AXButton", title="Send"), False),
    ],
)
def test_what_counts_as_a_deletion(el, yes):
    click = parse_line("click 10 10", width=100, height=100)
    assert deletes(click, [el]) is yes


def test_the_model_gets_the_screen_as_it_is_after_the_elements_were_read(monkeypatch):
    s, seen, *_ = session(monkeypatch, [['done "ok"']], [])
    s.ring.push(Frame(screen(0), *SIZE, s.clock.now()))
    shown, provider = [], s._planner_model("dashscope:x", False)
    plain = type(provider).stream

    async def query():
        s.ring.push(Frame(screen(3), *SIZE, s.clock.now(), changed=True))
        return [NEXT]

    async def watch(self, *a, images=(), **k):
        shown.extend(f.jpeg for f in images)
        async for chunk in plain(self, *a, images=images, **k):
            yield chunk

    s.ax_query = query
    monkeypatch.setattr(type(provider), "stream", watch)
    run(s, "hello")
    assert shown[0] == screen(3)


def test_the_model_is_told_to_write_one_action(monkeypatch):
    s, seen, *_ = session(monkeypatch, [['done "ok"']], [])
    run(s, "hello")
    assert stream.MAX_LINES == 1 and "(at most 1)" in seen[0][0]
    assert "Write one action, then stop" in seen[0][1]
