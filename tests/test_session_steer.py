"""Mid-turn steering: a user correction while a planner task runs adjusts
that task in place (feedback to the planner, current turn stops), instead
of refusing as busy. Starts that are not the user's own keep the refusal,
and a later final transcript from the CLI voice path steers the same way."""

import asyncio
import json
from types import SimpleNamespace

import pytest

from rafi.config import Config
from rafi.providers.fake import FakeProvider
from rafi.server.session import Session

from test_server import frame


def test_user_correction_steers_the_running_task(monkeypatch):
    async def run():
        planning = asyncio.Event()
        release = asyncio.Event()

        class Planner(FakeProvider):
            async def stream(self, *args, **kwargs):
                planning.set()
                await release.wait()
                yield 'done "ok"\n'

        holder: dict = {}

        async def send(raw):
            event = json.loads(raw)  # every event is well-formed JSON
            if event["type"] == "computer.commands":
                # Ack every command line like a real client would.
                results = [dict(cmd_id=c["cmd_id"], at=1, ok=True, error="") for c in event["data"]["cmds"]]
                asyncio.create_task(
                    holder["session"].receive(
                        json.dumps({"type": "computer.command.results", "data": {"results": results}})
                    )
                )

        monkeypatch.setattr("rafi.server.session.get_provider", lambda *_: Planner())
        session = Session(Config(provider="fake", decider="fake"), ws=SimpleNamespace(send=send))
        holder["session"] = session
        try:
            await session.receive(frame())
            session.target_app = "FixtureApp"  # scripted planners act only into a declared target
            task = await session.start("open Downloads and sort the PDFs", user=True)
            await planning.wait()
            brain = session.planning
            assert brain is not None and brain._run_active

            # Not the user's own start: still refused as busy.
            with pytest.raises(ValueError, match="busy"):
                await session.start("some other task")

            # A later final transcript steers the run (CLI voice path).
            brain.add_utterance("not this folder, open Archive")
            assert any("User correction" in f and "Archive" in f for f in brain.feedback)
            assert brain.interrupted.is_set()

            # A typed/spoken correction through start() steers in place:
            # same task, noted, no restart.
            brain.interrupted.clear()
            described = await session.start("Archive, not Downloads", user=True)
            assert described["task_id"] == task["task_id"]
            assert any("User correction" in f and "Archive, not Downloads" in f for f in brain.feedback)
            assert any(n.startswith("steered: Archive") for n in session.tasks.notes(task["task_id"]))
            assert brain.interrupted.is_set()
        finally:
            release.set()
            await asyncio.wait_for(session.job, timeout=3)
            await session.close()

    asyncio.run(asyncio.wait_for(run(), 5))


def _wire_gate(interrupted, answer):
    from rafi.config import Config
    from rafi.server.dispatch import WireGate

    async def label(_text):
        pass

    async def request(*_args, **_kwargs):
        if answer is None:
            await asyncio.Event().wait()
        return answer

    session = SimpleNamespace(
        cfg=Config(),
        mode="background",
        rehearsal=False,
        held=set(),
        typed_line=None,
        cmd_id=1,
        label=label,
        request=request,
        planning=SimpleNamespace(interrupted=interrupted),
    )
    return WireGate(session, SimpleNamespace())


def test_steering_withdraws_a_pending_confirmation():
    """While the pill waits, a steering interrupt cancels the ask (False)
    instead of blocking the turn until the client answers."""
    from rafi.commands import parse_line

    async def run():
        interrupted = asyncio.Event()
        gate = _wire_gate(interrupted, answer=None)
        cmd = parse_line('quit "Safari"')
        verdict = SimpleNamespace(reason="quits an app: quit \"Safari\"")
        ask = asyncio.ensure_future(gate.ask(cmd, verdict))
        await asyncio.sleep(0.05)
        interrupted.set()
        assert await asyncio.wait_for(ask, timeout=2) is False

    asyncio.run(run())


def test_an_answer_still_approves_when_nothing_interrupts():
    from rafi.commands import parse_line

    async def run():
        gate = _wire_gate(asyncio.Event(), answer=True)
        cmd = parse_line('quit "Safari"')
        verdict = SimpleNamespace(reason="quits an app: quit \"Safari\"")
        assert await asyncio.wait_for(gate.ask(cmd, verdict), timeout=2) is True

    asyncio.run(run())
