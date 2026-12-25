"""Live acts first, the screen has the last word, the planner is the way out."""

import asyncio
import json
from io import BytesIO
from unittest.mock import AsyncMock

import pytest
from PIL import Image, ImageDraw

from rafi.commands import parse_line
from rafi.live.resolve import Resolver, match_ax
from rafi.server.dispatch import stale
from rafi.server.freshness import same_place
from rafi.server.labels import unique_element
from rafi.types import Frame
from test_live import local_session
from test_live_on_demand import HELPER, act, helped_agent, reply, said, until, working_agent


def screen(seq_t, *boxes, size=(640, 480), quality=90):
    image = Image.new("RGB", size, "white")
    draw = ImageDraw.Draw(image)
    draw.rectangle((300, 200, 360, 220), fill="navy")  # the target
    for box in boxes:
        draw.rectangle(box, fill="black")
    out = BytesIO()
    image.save(out, "JPEG", quality=quality)
    return Frame(out.getvalue(), *size, seq_t, changed=True)


# ------------------------------------------------------------------ freshness
@pytest.mark.parametrize(
    "boxes, same",
    [
        ([], True),
        ([(0, 0, 60, 20), (600, 460, 639, 479)], True),  # a clock and a caret in two corners
        ([(330, 230, 331, 244)], True),  # a caret beside the target
        ([(290, 190, 370, 230)], False),  # another thing where the target was
        ([(310, 226, 372, 244)], False),  # a menu opened against it
    ],
)
def test_only_the_surroundings_of_the_target_decide(boxes, same):
    before, after = screen(0), screen(3, *boxes, quality=65)
    assert same_place(before, after, [(330, 210)]) is same
    assert stale(parse_line("click 330 210"), before, after, 3.0) is not same


def test_a_resized_picture_is_never_the_same_place():
    assert not same_place(screen(0), screen(1, size=(800, 600)), [(330, 210)])


def test_a_drag_is_checked_at_both_ends():
    before, after = screen(0), screen(3, (80, 80, 140, 140))
    assert stale(parse_line("drag 330 210 110 110"), before, after, 3.0)
    assert not stale(parse_line("drag 330 210 110 300"), before, after, 3.0)


@pytest.mark.parametrize("moved", [False, True])
def test_a_late_click_names_the_newest_frame_that_shows_its_target(moved):
    async def run():
        s, _ = local_session()
        s.local, s.cmd_id, sent = False, "c1", []

        async def request(key, event, timeout, *, cmds=None, **kw):
            sent.extend(cmds or [])
            return {"ok": True}

        s.request = request
        try:
            now = s.clock.now()
            seen = s.ring.push(screen(now - 4)) or s.ring.newest()
            s.ring.push(screen(now, (290, 190, 370, 230)) if moved else screen(now, (0, 0, 60, 20)))
            result = await s.brain().executor.execute(parse_line("click 330 210"), seen)
            if moved:
                assert result.error == "stale_target" and not sent
            else:
                assert sent[0]["frame_seq"] == s.ring.newest().seq != seen.seq
        finally:
            await s.close()

    asyncio.run(run())


# -------------------------------------------------------------- finding labels
def element(title, x=10, role="AXButton"):
    return {"role": role, "title": title, "x": x, "y": 20, "w": 40, "h": 10}


def test_only_one_control_with_that_exact_name_counts():
    assert unique_element([element("Create"), element("Create new", 90)], "create") == (30, 25)
    assert unique_element([element("Create"), element("Create", 90)], "Create") is None
    assert unique_element([element("Create", role="AXStaticText")], "Create") is None


def test_only_a_name_the_app_gives_is_matched_without_the_model():
    page = [element("Create"), element("Write with Siri", 90)]
    for said in ("create", "Create button"):
        assert match_ax(said, page)[0]["title"] == "Create"
    for said in ("the empty area below Write with Siri", "second Create", "Creat", ""):
        assert match_ax(said, page) is None
    assert match_ax("Create", [element("Create"), element("Create", 90)]) is None  # two: the model looks


class Grounder:
    name = "fake"

    def __init__(self, point, delay=0.0):
        self.point, self.delay = point, delay

    async def locate(self, target, frame):
        await asyncio.sleep(self.delay)
        return self.point


@pytest.mark.parametrize(
    "read, seen, expected",
    [
        (lambda f, t: (50, 60) if t == "Create button" else None, (1, 2), (50, 60, "label")),
        (lambda f, t: None, (1, 2), (1, 2, "grounder:fake")),
        (lambda f, t: (50, 60), None, (50, 60, "label")),
        (lambda f, t: None, None, None),
    ],
)
def test_exact_text_on_the_picture_beats_the_vision_model(read, seen, expected):
    resolver = Resolver(None, Grounder(seen), lambda: screen(0), read_label=read)
    found = asyncio.run(resolver.find("Create button"))
    assert (found and (found.x, found.y, found.via)) == expected


def test_a_slow_reader_does_not_hold_up_the_answer(monkeypatch):
    import time

    monkeypatch.setattr("rafi.live.resolve.LABEL_GRACE_S", 0.02)
    resolver = Resolver(None, Grounder((1, 2)), lambda: screen(0), read_label=lambda f, t: time.sleep(0.3))
    assert asyncio.run(resolver.find("Create")).via == "grounder:fake"


# --------------------------------------------------------- Live acts, then proof
MISSED = "click 1 2 (error: click_unverified)"


def run_agent(monkeypatch, scenario, *, doubts=(), result="click 1 2 (ok)"):
    async def run():
        s, agent, sent, ended = await helped_agent(monkeypatch)
        s.live_act = AsyncMock(return_value=[result])
        agent.doubt = AsyncMock(side_effect=list(doubts)) if doubts else None
        monkeypatch.setattr(agent, "_resolve_line", AsyncMock(return_value=("click 1 2", None)))
        try:
            await scenario(s, agent, sent)
        finally:
            ended.set()
            await s.close()

    asyncio.run(run())


def test_live_acts_itself_and_nothing_is_delegated(monkeypatch):
    async def scenario(s, agent, sent):
        await agent.typed("выбери Диман")
        await act(agent, "1", 'click @"Диман"')
        await reply(agent, "Чат открыт.")
        await until(lambda: not agent.tasks)
        agent.doubt.assert_not_awaited()  # every action went through: only Live's own quick review
        await reply(agent, "NOTHING_LEFT")
        assert said(s) == ["Чат открыт."]
        s.live_act.assert_awaited_once()
        s.start.assert_not_awaited()
        assert not agent.doubted

    run_agent(monkeypatch, scenario, doubts=[0.1])


@pytest.mark.parametrize("second", ["Круг нарисован.", "NOTHING_LEFT"])
def test_a_false_claim_goes_to_the_planner_and_is_never_told(monkeypatch, second):
    async def scenario(s, agent, sent):
        await agent.typed("нарисуй красный круг")
        await act(agent, "1", 'click @"Ellipse"')
        await reply(agent, "Круг нарисован.")
        await until(lambda: agent.doubted)
        await until(lambda: not agent.tasks)
        s.start.assert_not_awaited()  # Live gets one more try first
        await reply(agent, second)
        await until(lambda: s.start.await_count == 1)
        assert said(s) == []
        assert s.start.await_args.args == ("нарисуй красный круг",)
        assert s.start.await_args.kwargs["verified"] and s.start.await_args.kwargs["provider"] == HELPER

    run_agent(monkeypatch, scenario, doubts=[0.95], result=MISSED)


@pytest.mark.parametrize(
    "claim, record", [("Готово", "click 1 2 (ok)"), ("Какую Анну?", MISSED), ("Готово", "click 1 2 (denied: no)")]
)
def test_questions_and_refusals_are_never_doubted(monkeypatch, claim, record):
    async def scenario(s, agent, sent):
        agent._new_request("открой чат")
        agent.record, agent.claim = (record,), claim
        assert not await agent._contradicted("открой чат")
        agent.doubt.assert_not_awaited()

    run_agent(monkeypatch, scenario, doubts=[1.0])


def test_a_moved_target_is_found_again_once(monkeypatch):
    async def scenario(s, agent, sent):
        s.live_act = AsyncMock(side_effect=[["click 1 2 (error: stale_target)"], ["click 5 6 (ok)"]])
        agent._resolve_line = AsyncMock(side_effect=[("click 1 2", None), ("click 5 6", None)])
        assert (await agent.tool_act(['click @"Диман"']))["ok"]
        assert [c.args[0] for c in s.live_act.await_args_list] == [["click 1 2"], ["click 5 6"]]

    run_agent(monkeypatch, scenario)


# ------------------------------------------------------- "open X" that is no app
def instant_session(options):
    s, _ = local_session()
    s.typed_options = options

    async def request(key, event, timeout, **kw):
        return {"ok": False, "error": "open_not_found"}

    s.local, s.request = False, request
    s.model_may_know = lambda code, intent: code == "open_not_found"
    return s


def test_open_a_contact_goes_to_live_as_the_same_task():
    async def run():
        s = instant_session({"provider": "fake"})
        typed = AsyncMock()

        async def live_start(*a, **kw):
            s.live = AsyncMock(typed=typed, reply_due=False)

        s.live_start = live_start
        try:
            task = await s.start("открой диман", user=True)
            await s.job
            await s.typed_send
            typed.assert_awaited_once()
            assert typed.await_args.args[0] == "открой диман" and "диман" in typed.await_args.args[1]
            assert s.typed_task == task["task_id"] and len(s.tasks.list()) == 1
        finally:
            s.live = None
            await s.close()

    asyncio.run(run())


def test_stop_while_live_connects_ends_the_task():
    async def run():
        s = instant_session({"provider": "fake"})
        connecting = asyncio.Event()

        async def live_start(*a, **kw):
            connecting.set()
            await asyncio.sleep(30)

        s.live_start = live_start
        try:
            task = await s.start("открой диман", user=True)
            await asyncio.wait_for(connecting.wait(), 5)
            await s.stop()
            assert s.describe(s.tasks.get(task["task_id"]))["state"] == "stopped"
        finally:
            await s.close()

    asyncio.run(run())


def test_the_verified_planner_takes_it_when_live_does_not_open():
    async def run():
        s = instant_session({"provider": "qwen:test"})
        s.live_start = AsyncMock(side_effect=RuntimeError("offline"))
        start = s.start
        try:
            task = await start("открой диман", user=True)
            s.start = AsyncMock()
            await s.job
            await s.typed_send
            options = s.start.await_args.kwargs
            assert options["provider"] == HELPER and options["verified"] and options["key"] == task["task_id"]
        finally:
            await s.close()

    asyncio.run(run())


def test_working_agent_has_no_second_opinion_without_a_planner(monkeypatch):
    async def run():
        s, agent, _ = await working_agent(monkeypatch)
        try:
            assert agent.doubt is None
        finally:
            await s.close()

    asyncio.run(run())


# ------------------------------------------------------------ installed apps
def test_both_models_know_the_app_names_before_the_first_open(monkeypatch):
    from rafi.live.agent import LiveAgent
    from rafi.live.fake import FakeLiveBackend

    async def run():
        s, _ = local_session()
        try:
            await s.receive(
                json.dumps({"type": "client.state", "data": {"held": [], "installed_apps": "Notes, Yandex"}})
            )
            await s.receive(json.dumps({"type": "client.state", "data": {"held": []}}))  # said once, still known
            assert "installed_apps" not in s.state
            assert any("Notes, Yandex" in h for h in s.brain(planning=True).hints)
            backend = FakeLiveBackend(script=[])
            agent = LiveAgent(s, backend, None, None)
            await agent.start()
            assert "Notes, Yandex" in backend.system
            await agent.close()
        finally:
            await s.close()

    asyncio.run(run())


# ------------------------------------------------------------ no needless turns
def test_coordinates_of_a_grid_model_become_pixels_and_known_places_stay():
    async def run():
        s, _ = local_session()
        await s.live_start()
        try:
            agent = s.live
            frame = s.ring.newest()
            agent.backend.coordinate_space = "norm1000"
            line, err = await agent._resolve_line("click 500 500")
            cmd = parse_line(line)
            assert err is None and (cmd.args["x"], cmd.args["y"]) == (frame.width // 2, frame.height // 2)
            found = await agent.tool_find("Search button")
            place = agent.refs[found["ref"]]
            line, err = await agent._resolve_line(f"click {place.x} {place.y}")
            assert err is None and line == f"click {place.x} {place.y}"
        finally:
            await s.close()

    asyncio.run(run())


def test_small_talk_gets_no_second_turn(monkeypatch):
    async def scenario(s, agent, sent):
        await agent.typed("Привет")
        before = sent.await_count
        await reply(agent, "Привет!")
        await until(lambda: not agent.tasks)
        assert sent.await_count == before and not agent.reply_due

    run_agent(monkeypatch, scenario)


def test_a_request_whose_last_action_failed_is_not_done(monkeypatch):
    async def scenario(s, agent, sent):
        await agent.typed("выбери Диман")
        agent._note_act({"ok": False, "error": "could not find 'Диман' on screen"})
        assert agent.unproven
        agent._note_act({"ok": True, "done": ["click 1 2 (ok)"]})
        assert not agent.unproven

    run_agent(monkeypatch, scenario)


# ------------------------------------------- the model picks from the app's own list
@pytest.mark.parametrize(
    "answer, expected",
    [
        ("element 2", (300, 110)),
        ("click 210 105", (300, 110)),  # the edge of the field: its centre
        ("click 600 300", (600, 300)),  # nothing the app reports is there
        ("element 9", None),
        ('say "not found"', None),
    ],
)
def test_the_model_chooses_the_element_and_the_app_gives_its_place(answer, expected):
    from types import SimpleNamespace

    from rafi.live.resolve import ProviderGrounder

    page = [element("Menu"), {"role": "AXTextField", "title": "", "x": 200, "y": 100, "w": 200, "h": 20}]
    asked = []

    async def stream(messages, **kw):
        asked.append(messages[-1].content)
        yield answer

    async def ax():
        return page

    grounder = ProviderGrounder.__new__(ProviderGrounder)
    grounder.provider = SimpleNamespace(stream=stream, coordinate_space="pixels")
    grounder.name, grounder.calls, grounder.input_tokens, grounder.output_tokens = "fake", 0, 0, 0
    found = asyncio.run(Resolver(ax, grounder, lambda: screen(0)).find("where one types a query", wait_s=0))
    assert (found and (found.x, found.y)) == expected
    assert "2. AXTextField" in asked[0]
