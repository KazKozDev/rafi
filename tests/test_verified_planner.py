"""Offline replay of the December 23 requests. No model, desktop or network."""

import asyncio
from unittest.mock import AsyncMock

import pytest

from rafi.decide import Answer
from rafi.live.base import LiveEvent
from rafi.live.routing import needs_plan
from rafi.server.progress import Progress, Step
from rafi.types import Frame
from test_live import jpeg, local_session
from test_background_recovery import planner
from test_live_on_demand import helped_agent, HELPER


@pytest.mark.parametrize(
    "text, expected",
    [
        ("нарисуй красный круг", True),
        ("выбери интрумент и нарисуй красный круг", True),
        ("открой редактор создай новый файл напиши привет мир", True),
        ("посмотри на сайте грамота ру как пишется ютуб", True),
        ("Поищи в Google, кто участник выборов во Франции.", True),
        ("как пишется слово YouTube.", False),
        ("Покажи где инструмент Эллипс", False),
        ("draw a circle in Editor", True),
        ("How do I delete a layer?", False),
        ("покажи, где нажать", False),
        ("не отправь случайно", False),
    ],
)
def test_route(text, expected):
    assert needs_plan(text) is expected


@pytest.mark.parametrize("spoken", [True, False])
def test_plan_before_live_action(monkeypatch, spoken):
    async def run():
        s, agent, sent, ended = await helped_agent(monkeypatch)
        agent.planner_first = True
        text = "нарисуй красный круг"
        try:
            if spoken:
                event = LiveEvent("transcript_in", text=text, final=True)
                await agent._on_event(event)
                assert event.args["planned"]
            else:
                await agent.typed(text)
            assert s.start.await_args.args == (text,)
            assert s.start.await_args.kwargs["verified"]
            assert s.start.await_args.kwargs["provider"] == HELPER
            sent.assert_not_awaited()
            s.live_act.assert_not_awaited()
        finally:
            ended.set()
            await s.close()

    asyncio.run(run())


def test_animated_screen_cannot_mask_failed_cycle():
    progress = Progress("open file", None)
    for i, line in enumerate(["click 10 5", "press t"] * 2):
        progress.steps.append(Step(line, i, 0.1))
    assert progress.loops("click 10 5")
    assert not progress.loops("press cmd+n")


async def replay(monkeypatch, goal, turns, scores, error=None, *, live=False, approve=True):
    seen, lines, checks = [], [], []
    planner(monkeypatch, turns, seen)
    s, _ = local_session()
    s.cfg.app_response_timeout_s = 0.1

    async def decide(questions, *, text, images):
        checks.append((questions[0].name, len(images)))
        return [Answer(questions[0].name, "predicate", probability=scores.pop(0))]

    from rafi.server.session import get_decider

    verifier = AsyncMock()
    verifier.decide.side_effect = decide
    monkeypatch.setattr(
        "rafi.server.session.get_decider",
        lambda spec, cfg: verifier if spec.startswith("structured:") else get_decider(spec, cfg),
    )

    async def request(key, event, timeout, *, cmds=None, **kw):
        if event == "confirm.request":
            return approve
        line = cmds[0]["line"]
        lines.append(line)
        s.ring.push(Frame(jpeg(), 1280, 831, s.clock.now() + 0.3, changed=True))
        if error and line.startswith("type"):
            return dict(ok=False, error=error)
        return dict(ok=True)

    s.request = request
    try:
        if live:
            from rafi.live.fake import FakeLiveBackend

            monkeypatch.setattr(FakeLiveBackend, "planner_first", True, raising=False)
            monkeypatch.setattr(FakeLiveBackend, "planner", HELPER, raising=False)
            assert await s.type_to_live(goal, {"autoClose": True})
            assert s.live.backend.tools == ["draw", "task"]
            key = s.typed_task
            await s.typed_send
        else:
            task = await s.start(goal, provider=HELPER, verified=True)
            key = task["task_id"]
        await s.job
        if live:
            await asyncio.gather(*s.live.tasks)
            await s.end_typed()
            assert len(s.tasks.list()) == 1
        d = s.describe(s.tasks.get(key))
        return d, lines, checks, seen
    finally:
        await s.close()


@pytest.mark.parametrize("score, state", [(0.96, "done"), (0.5, "stopped"), (None, "stopped")])
def test_text_recovery(monkeypatch, score, state):
    d, lines, checks, seen = asyncio.run(
        replay(
            monkeypatch,
            "напиши привет мир",
            [['type "привет мир"', "press enter"], ['done "текст введён"']],
            [score, 0.98],
            "type_unverified",
        )
    )
    assert lines == ['type "привет мир"'], d
    assert d["state"] == state, d
    assert checks == ([("effect", 2), ("complete", 1)] if state == "done" else [("effect", 2)]), d
    if state == "done":
        assert "exact text is visible" in seen[1][1]


def test_overlay_never_counts_as_artwork(monkeypatch):
    d, lines, checks, _ = asyncio.run(
        replay(monkeypatch, "нарисуй красный круг", [["circle 64 42 30"], ['done "готово"']], [0.1] * 3)
    )
    assert not lines
    assert d["state"] == "stopped" and checks == [("complete", 1)] * 3, d


def test_search_snippet_replans(monkeypatch):
    d, lines, checks, seen = asyncio.run(
        replay(
            monkeypatch,
            "посмотри на сайте грамота ру как пишется ютуб",
            [['done "ютуб"'], ['open "https://gramota.ru"'], ['done "ютуб"']],
            [0.1, 0.98],
        )
    )
    assert lines == ['open "https://gramota.ru"'], d
    assert d["state"] == "done" and checks == [("complete", 1), ("complete", 1)], d
    assert "Final evidence missing" in seen[1][1]


def test_closing_live_never_confirms_pending_request():
    async def run():
        s, _ = local_session()
        try:
            await s.live_start()
            s.live.planner_first = True
            await s.begin_typed("нарисуй круг")
            key = s.typed_task
            await s.live_stop()
            assert s.describe(s.tasks.get(key))["state"] == "stopped"
        finally:
            await s.close()

    asyncio.run(run())


def test_no_visual_answer_never_uses_local_neutral_score(monkeypatch):
    d, lines, checks, _ = asyncio.run(replay(monkeypatch, "нарисуй красный круг", [['done "круг готов"']], []))
    assert d["state"] == "stopped" and not lines and checks == [("complete", 1)]


def test_only_first_change_on_each_screenshot(monkeypatch):
    d, lines, checks, _ = asyncio.run(
        replay(
            monkeypatch,
            "нарисуй красный круг",
            [["click 43 25", 'type "#FF0000"', 'done "готово"'], ["drag 50 50 150 150"], ['done "готово"']],
            [0.98],
        )
    )
    assert [line.split()[0] for line in lines] == ["click", "drag"], d
    assert d["state"] == "done" and checks == [("complete", 1)]


def test_no_repeated_input_after_visual_recovery(monkeypatch):
    d, lines, _, _ = asyncio.run(
        replay(
            monkeypatch,
            "напиши привет мир",
            [['type "привет мир"'], ['type "привет мир"'], ['done "текст введён"']],
            [0.98, 0.97],
            "type_unverified",
        )
    )
    assert lines == ['type "привет мир"'] and d["state"] == "done"


def test_repeated_click_switches_strategy(monkeypatch):
    d, lines, _, seen = asyncio.run(
        replay(
            monkeypatch,
            "открой редактор создай новый файл",
            [["click 43 25"]] * 3 + [["press cmd+n"], ['done "создан"']],
            [0.98],
        )
    )
    assert len(lines) == 3 and lines[-1] == "press cmd+n", (d, lines)
    assert "Repeated action blocked" in seen[3][1] and d["state"] == "done"


def test_no_unverified_fallback_when_qwen_is_unavailable():
    from rafi.server.session import LiveStartError

    async def run():
        s, _ = local_session()
        s.owner = True
        s.live_start = AsyncMock(side_effect=LiveStartError("offline"))
        s.start = AsyncMock()
        try:
            assert await s.type_to_live("нарисуй круг", {"provider": "qwen:test"})
            s.start.assert_awaited_once_with("нарисуй круг", provider=HELPER, verified=True, user=True)
        finally:
            await s.close()

    asyncio.run(run())


@pytest.mark.parametrize("scores, expected", [([0.96], "done"), ([None], "stopped")])
def test_one_live_task_through_final_verdict(monkeypatch, scores, expected):
    d, lines, checks, _ = asyncio.run(
        replay(monkeypatch, "нарисуй красный круг", [["drag 50 50 150 150"], ['done "нарисован"']], scores, live=True)
    )
    assert d["state"] == expected, d
    assert len(lines) == 1 and checks == [("complete", 1)]


def test_user_refusal_cannot_be_overridden_by_vision(monkeypatch):
    d, lines, checks, _ = asyncio.run(
        replay(monkeypatch, "напиши привет мир", [['type "привет мир"']], [1.0], approve=False)
    )
    assert d["state"] == "stopped" and not lines and not checks


def test_qwen_transcript_does_not_trigger_a_second_response(monkeypatch):
    from rafi.live.qwen import QwenOmniBackend, RealtimeBackend

    async def stream(self):
        yield LiveEvent("transcript_in", text="нарисуй круг", final=True)
        yield LiveEvent("turn_complete")

    async def run():
        s, agent, _, ended = await helped_agent(monkeypatch)
        try:
            qwen = QwenOmniBackend("test", api_key="fixture")
            qwen.send_text = AsyncMock()
            monkeypatch.setattr(RealtimeBackend, "events", stream)
            agent.planner_first = True
            events = qwen.events()
            await agent._on_event(await anext(events))
            await anext(events)
            s.start.assert_awaited_once()
            qwen.send_text.assert_not_awaited()
        finally:
            ended.set()
            await s.close()

    asyncio.run(run())


def test_held_frame_is_never_sent_and_a_hold_invalidates_an_inflight_verdict():
    async def run():
        s, _ = local_session()
        verifier = AsyncMock()

        async def hold(*a, **kw):
            s.note_frames_held("private")
            return [Answer("complete", "predicate", probability=1)]

        verifier.decide.side_effect = hold
        progress = Progress("нарисуй круг", verifier)
        try:
            from rafi.server.progress import COMPLETE

            for _ in range(2):
                assert await progress.judge(s, COMPLETE, "test", [s.ring.newest()]) is None
            verifier.decide.assert_awaited_once()
        finally:
            await s.close()

    asyncio.run(run())


def test_goal_correction_during_verification_invalidates_old_answer():
    async def run():
        s, _ = local_session()
        b = s.brain()
        verifier = AsyncMock()

        async def steer(*a, **kw):
            b.steer("синий, не красный")
            return [Answer("complete", "predicate", probability=1)]

        verifier.decide.side_effect = steer
        progress = Progress("нарисуй красный круг", verifier)
        try:
            assert await progress.finish(b, "красный круг нарисован") == 0
            assert not progress.verified
        finally:
            await s.close()

    asyncio.run(run())


def test_escape_continues_to_next_decision(monkeypatch):
    d, lines, checks, seen = asyncio.run(
        replay(
            monkeypatch,
            "открой редактор создай новый документ нарисуй красный круг",
            [
                ['open "Example Editor 2025"'],
                ["press cmd+n"],
                ["click 320 240"],
                ["press escape"],
                ["drag 50 50 150 150"],
                ['done "нарисован"'],
            ],
            [0.98],
            live=True,
        )
    )
    assert d["state"] == "done" and len(lines) == 5
    assert "after press" in seen[4][1] and "press escape" in seen[4][1]
    assert checks == [("complete", 1)]


@pytest.mark.parametrize("receive", ["early", "retry", "missing"])
def test_observation_never_reissues_action(monkeypatch, receive):
    from rafi.clock import ActionTiming
    from rafi.commands import parse_line

    async def run():
        s, _ = local_session()
        try:
            before = s.ring.newest()
            b = s.brain()
            b._last_dispatch_client_t = 10.0
            b.progress = Progress("close menu", AsyncMock())
            timing = ActionTiming(1, 1, "press escape", dispatched_t=1.0)
            monkeypatch.setattr("rafi.server.progress.FRAME_TIMEOUT", 0.05)
            # Stale pixels delivered after the acknowledgement never qualify.
            s.ring.push(Frame(before.jpeg, 1280, 831, 1.1, meta={"captured": 9.9}))

            def push():
                s.ring.push(
                    Frame(
                        before.jpeg,
                        1280,
                        831,
                        0.95 if receive == "early" else 1.2,
                        changed=False,
                        meta={"captured": 10.01},
                    )
                )

            if receive == "early":
                push()
            elif receive == "retry":
                asyncio.get_running_loop().call_later(0.07, push)
            await b.progress.observe(b, parse_line("press escape"), before, timing, None)
            b.progress.verifier.decide.assert_not_awaited()
            assert b.killswitch.stopped == (receive == "missing")
            if receive != "missing":
                assert b.progress.last_frame == 3
                assert "No visible change" in b.feedback[-1]
            else:
                assert "screen capture unavailable" in b.killswitch.reason
        finally:
            await s.close()

    asyncio.run(run())


def test_misses_count_across_escape_and_jitter():
    progress = Progress("create file", None)
    for i, line in enumerate(["click 320 240", "press escape", "click 320 241", "press escape"]):
        progress.steps.append(Step(line, i, None, changed=True))
    assert progress.loops("double 329 240")
    assert not progress.loops("click 981 646")


@pytest.mark.parametrize(
    "matches, expected",
    [
        ([("Create", 1.0, 0.7667, 0.7785)], (981, 646)),
        ([("Create", 1.0, 0.7667, 0.7785), ("Create", 0.9, 0.33, 0.4)], None),
        ([("Create", 0.1, 0.7667, 0.7785)], None),
        ([("Create new", 1.0, 0.7667, 0.7785)], None),
    ],
)
def test_local_label_matches(monkeypatch, matches, expected):
    from rafi.server import labels

    monkeypatch.setattr(labels, "_read", lambda f: matches)
    assert labels.label_center(Frame(b"", 1280, 831, 0), "Create") == expected


@pytest.mark.parametrize("label,width,height", [("Apply", 800, 600), ("Готово", 1920, 1080), ("Next", 1080, 1920)])
def test_label_uses_current_frame_and_caption(monkeypatch, label, width, height):
    from rafi.server import labels

    frame = Frame(b"", width, height, 0)
    monkeypatch.setattr(labels, "_read", lambda f: [(label, 1.0, 0.25, 0.75)])
    assert labels.label_center(frame, label) == (width // 4, height * 3 // 4)
    assert labels.label_center(frame, "Other") is None


@pytest.mark.parametrize("hit, expected", [(True, ["click 981 646"]), (False, [])])
def test_exact_label_in_planner(monkeypatch, hit, expected):
    from brain_host import as_brain_host
    from rafi.server import labels

    as_brain_host(monkeypatch, "macos")
    monkeypatch.setattr(labels, "label_center", lambda f, text: (981, 646) if text == "Create" and hit else None)
    d, lines, checks, seen = asyncio.run(
        replay(monkeypatch, "открой новый документ", [['point "Create"'], ['done "created"']], [0.98 if hit else None])
    )
    assert lines == expected, (d, seen[-1][1][-400:])
    assert d["state"] == ("done" if hit else "stopped")


def test_label_does_not_follow_stale_coordinates():
    from rafi.server.dispatch import stale
    from rafi.commands import parse_line
    from test_settle_race import jpeg as picture

    a = Frame(picture("black"), 128, 96, 0)
    b = Frame(picture("white"), 128, 96, 0.1)
    assert stale(parse_line("click 50 50"), a, b, 0.12, check_immediately=True)


def test_local_label_click_respects_denial(monkeypatch):
    from brain_host import as_brain_host
    from rafi.server import labels

    as_brain_host(monkeypatch, "macos")
    monkeypatch.setattr(labels, "label_center", lambda f, text: (981, 646))
    d, lines, checks, seen = asyncio.run(
        replay(monkeypatch, "delete the file", [['point "Delete"'], ['done "deleted"']], [0.98], approve=False)
    )
    assert 'point "<label>"' in seen[0][0]
    assert not lines and not checks and d["state"] == "stopped", (d, lines)
