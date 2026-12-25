"""First-run helpers: doctor fixes in plain words, serve fallbacks, the no-key demo."""

import asyncio
import json
from contextlib import asynccontextmanager
from io import BytesIO

from PIL import Image

import pytest

from ws_test_server import APP_OWNER_TOKEN, owner_fields, socket_dir, ws_connection

from rafi.cli import (
    app_selection,
    build_parser,
    doctor_fixes,
    doctor_notes,
    exit_with_app,
    main,
    selected_key_report,
    serve_notes,
)
from rafi.commands import Command, parse_all, parse_line
from rafi.config import Config
from rafi.providers import get_provider
from rafi.providers.fake import DEMO_SCRIPT
from rafi.server import Hub
from rafi.server.dispatch import DryRunOnly, WireSink
from rafi.server.session import HEADER, Session

FAKE_OR_KEY = "sk-or-v1-" + "x" * 24  # synthetic, built at runtime
ALL_OK = [
    ("Screen Recording", "ok", ""),
    ("Input Monitoring", "ok", ""),
    ("Post events", "ok", ""),
    ("Accessibility", "ok", ""),
    ("Microphone", "ok", ""),
]


def _clear_keys(monkeypatch):
    for name in (
        "DASHSCOPE_API_KEY",
        "GEMINI_API_KEY",
        "GOOGLE_API_KEY",
        "TYPESAFE_API_KEY",
    ):
        monkeypatch.delenv(name, raising=False)


def test_doctor_all_good(monkeypatch):
    _clear_keys(monkeypatch)
    monkeypatch.setenv("DASHSCOPE_API_KEY", "x")
    assert doctor_fixes(ALL_OK, {"dashscope"}, set(), Config()) == []
    assert doctor_notes(Config()) == []


def test_doctor_explains_missing_permissions_and_keys(monkeypatch):
    _clear_keys(monkeypatch)
    perms = [("Screen Recording", "MISSING", ""), ("Accessibility", "ok", ""), ("Microphone", "DENIED", "")]
    fixes = doctor_fixes(perms, set(), set(), Config(), host_app="Terminal")
    text = "\n".join(fixes)
    assert len(fixes) == 3
    assert "Screen Recording is off" in text and "turn on Terminal" in text
    assert "Privacy_ScreenCapture" in text
    assert "Microphone is blocked for Terminal" in text
    assert "No model is reachable" in text and "fake:demo" in text
    assert not any("MISSING" in f for f in fixes)
    assert doctor_notes(Config()) == []  # the default checker needs no key
    # A Gemini Decision checker names the key it reads.
    note = doctor_notes(Config(decider="gemini-decision"))[0]
    assert (
        "gemini-decision has no key" in note
        and "offline 'local' checker" in note
        and "set GEMINI_API_KEY" in note
        and "DASHSCOPE" not in note
    )


def test_doctor_points_to_a_model_you_have_a_key_for(monkeypatch):
    _clear_keys(monkeypatch)
    monkeypatch.setenv("GEMINI_API_KEY", "x")
    fixes = doctor_fixes(ALL_OK, {"gemini"}, set(), Config(provider="dashscope:qwen3.8-omni-flash"))
    assert any("needs DASHSCOPE_API_KEY" in f and "--provider gemini:" in f for f in fixes)


def test_doctor_local_server_counts_as_a_model(monkeypatch):
    _clear_keys(monkeypatch)
    fixes = doctor_fixes(ALL_OK, set(), {"ollama"}, Config(provider="ollama:llama3", decider="local"))
    assert fixes == []


def test_serve_falls_back_to_local_decider(monkeypatch):
    _clear_keys(monkeypatch)
    cfg = Config(provider="fake:demo", decider="gemini-decision:gemini-decision-2")
    notes = serve_notes(cfg)
    assert cfg.decider == "local" and "offline" in notes[0]
    cfg = Config(provider="dashscope:qwen3.8-omni-flash", decider="local")
    assert any("DASHSCOPE_API_KEY" in n for n in serve_notes(cfg))


@pytest.mark.parametrize("env", ["DASHSCOPE_API_KEY", "TEST_QWEN_KEY", None])
def test_the_selected_models_key(monkeypatch, env):
    _clear_keys(monkeypatch)
    provider = "dashscope:test"
    cfg = Config(provider=provider, decider=f"structured:{provider}")
    if env == "TEST_QWEN_KEY":
        cfg.set_key_env("dashscope", env)
    if env:
        monkeypatch.setenv(env, "synthetic-key")

    report = "\n".join(selected_key_report(cfg, None, None))
    notes = "\n".join(serve_notes(cfg))
    assert "synthetic-key" not in report + notes
    if env:
        assert cfg.decider == f"structured:{provider}"
        assert f"${env}" in report and f"uses {env}" in notes
    else:
        assert cfg.decider == "local"
        assert "NOT set" in report and "needs DASHSCOPE_API_KEY" in notes


def test_serve_says_where_the_key_came_from(monkeypatch):
    _clear_keys(monkeypatch)
    monkeypatch.setenv("DASHSCOPE_API_KEY", FAKE_OR_KEY)
    monkeypatch.setenv("RAFI_APP_KEYS", "DASHSCOPE_API_KEY")
    notes = serve_notes(Config(provider="dashscope:qwen3.8-omni-flash", decider="local"))
    assert notes[-1] == "model dashscope:qwen3.8-omni-flash uses DASHSCOPE_API_KEY, from Rafi.app (Keychain)"
    assert len(notes) == 1
    assert not any("sk-or" in n for n in notes)
    monkeypatch.delenv("RAFI_APP_KEYS")
    assert serve_notes(Config(provider="dashscope:qwen3.8-omni-flash", decider="local"))[-1].endswith(
        "from this environment"
    )


def test_serve_without_key_says_who_should_supply_it(monkeypatch):
    _clear_keys(monkeypatch)
    monkeypatch.setenv("RAFI_APP_KEYS", "")  # started by the app, nothing saved
    assert (
        "not saved in Rafi.app" in serve_notes(Config(provider="dashscope:qwen3.8-omni-flash", decider="local"))[-1]
    )
    monkeypatch.delenv("RAFI_APP_KEYS")  # started by hand
    monkeypatch.setattr("sys.platform", "darwin")
    note = serve_notes(Config(provider="dashscope:qwen3.8-omni-flash", decider="local"))[-1]
    assert "export DASHSCOPE_API_KEY=" in note and "reach only the brain the app starts" in note


@pytest.mark.parametrize("platform", ["linux", "win32"])
def test_missing_key_advice_matches_preview_platform(monkeypatch, platform):
    _clear_keys(monkeypatch)
    monkeypatch.delenv("RAFI_APP_KEYS", raising=False)
    monkeypatch.setattr("sys.platform", platform)
    note = serve_notes(Config(provider="dashscope:qwen3.8-omni-flash", decider="local"))[-1]
    assert "needs DASHSCOPE_API_KEY" in note and "Rafi.app" not in note
    if platform == "win32":
        assert "user environment variables" in note and "export " not in note
        assert "restart" in note
    else:
        assert "export DASHSCOPE_API_KEY=" in note


class _Run:
    def __init__(self, provider, has_key):
        self.provider, self.has_key, self.calls = provider, has_key, []

    def __call__(self, argv):
        from types import SimpleNamespace

        self.calls.append(argv)
        if argv[0].endswith("defaults"):
            return SimpleNamespace(returncode=0 if self.provider else 1, stdout=(self.provider or "") + "\n")
        return SimpleNamespace(returncode=0 if self.has_key else 44, stdout="")


def test_doctor_names_the_selected_model_and_its_key(monkeypatch):
    _clear_keys(monkeypatch)
    monkeypatch.setenv("RAFI_KEYCHAIN_SERVICE", "ai.rafi.test")
    run = _Run("Alibaba DashScope", True)
    app = app_selection(run)
    assert app == ("Alibaba DashScope", True)
    keychain_call = run.calls[1]
    assert keychain_call[:2] == ["/usr/bin/security", "find-generic-password"]
    assert "-w" not in keychain_call and "-g" not in keychain_call  # never reads the secret
    assert keychain_call[keychain_call.index("-s") + 1] == "ai.rafi.test"
    lines = selected_key_report(Config(provider="dashscope:qwen3.8-omni-flash"), *app)
    assert lines[0] == (
        "Selected model: dashscope:qwen3.8-omni-flash. FAIL: its key DASHSCOPE_API_KEY or ALIBABA_API_KEY is NOT set in this terminal, "
        "so every request to a brain started here fails."
    )
    assert "saved in the Keychain" in lines[1] and "only to the brain the app starts" in lines[1]

    monkeypatch.setenv("DASHSCOPE_API_KEY", FAKE_OR_KEY)
    lines = selected_key_report(
        Config(provider="dashscope:qwen3.8-omni-flash"), *app_selection(_Run("Alibaba DashScope", False))
    )
    assert "available here (from $DASHSCOPE_API_KEY)" in lines[0]
    assert "no DASHSCOPE_API_KEY is saved in the app" in lines[1]
    assert not any("sk-or" in line for line in lines)

    assert selected_key_report(Config(provider="fake:demo"), *app_selection(_Run("Demo", True))) == [
        "Selected model: fake:demo (needs no key)",
        "Rafi.app uses Demo, which needs no key.",
    ]
    assert app_selection(_Run(None, True)) == (None, None)  # app never opened


def test_brain_exits_when_the_app_closes_its_stdin(monkeypatch):
    import os
    import signal
    import threading

    fired = threading.Event()
    monkeypatch.setattr(os, "kill", lambda pid, sig: fired.set() if sig == signal.SIGTERM else None)
    r, w = os.pipe()
    exit_with_app(os.fdopen(r, "rb"))
    assert not fired.wait(0.2)  # the app is still there
    os.close(w)  # the app went away
    assert fired.wait(2)


def test_serve_parser_accepts_provider_flags():
    args = build_parser().parse_args(["serve", "--port", "9999", "--provider", "fake:demo", "--decider", "local"])
    assert args.port == 9999 and args.provider == "fake:demo"


def test_serve_treats_off_and_none_pointer_as_disabled(monkeypatch, capsys):
    async def fake_serve(*args, **kwargs):
        return None

    monkeypatch.setattr("rafi.server.serve", fake_serve)
    for value in ("off", "none"):
        args = build_parser().parse_args(["serve", "--provider", "fake:demo", "--decider", "local", "--pointer", value])
        assert args.func(args) in (None, 0)
    captured = capsys.readouterr()
    assert "unknown pointer" not in captured.err and captured.out.count("brain listening on") == 2


def test_demo_script_is_valid_and_harmless():
    parsed = parse_all(DEMO_SCRIPT, width=1280, height=800)
    assert all(isinstance(p, Command) for p in parsed), parsed
    assert [p.verb for p in parsed] == ["say", "move", "click", "type", "done"]
    assert get_provider("fake:demo", Config()).scripts == [DEMO_SCRIPT]


def _frame(seq=1, color="white"):
    buf = BytesIO()
    Image.new("RGB", (1280, 800), color).save(buf, "JPEG")
    return HEADER.pack(1, 0.5, seq) + buf.getvalue()


async def _send(ws, kind, **data):
    await ws.send(json.dumps(dict(type=kind, data=data)))


def test_demo_runs_end_to_end():
    """What the app's demo does, with no key and no network: the scripted
    model runs against a declared target app, like any other command."""

    async def run():
        hub = Hub(Config(provider="fake:demo", decider="local"))
        with socket_dir() as tmp:
            async with ws_connection(hub.websocket, tmp + "/ws") as ws:
                await _send(
                    ws,
                    "session.create",
                    mode="background",
                    modes=["background"],
                    target_app="FixtureApp",
                    capture="screen",
                )
                await ws.send(_frame())
                await _send(ws, "input.text.append", text="show me a dry run")
                lines, said = [], []
                lines_seq = [1]
                async with asyncio.timeout(10):
                    while True:
                        ev = json.loads(await ws.recv())
                        d = ev["data"]
                        if ev["type"] == "computer.commands":
                            for c in d["cmds"]:
                                lines.append(c["line"])
                                await _send(
                                    ws, "computer.command.results", results=[dict(cmd_id=c["cmd_id"], at=1, ok=True)]
                                )
                                lines_seq[0] += 1
                                seq = lines_seq[0]
                                await ws.send(_frame(seq, "red" if seq % 2 else "gray"))
                                await _send(ws, "media.frame.meta", seq=seq, display=7)
                        elif ev["type"] == "confirm.request":
                            await _send(ws, "confirm.reply", confirm_id=d["confirm_id"], approved=True)
                        elif ev["type"] == "say":
                            said.append(d["text"])
                        elif ev["type"] == "error":
                            raise AssertionError(d)
                        elif ev["type"] == "task.updated" and d["state"] in ("done", "stopped"):
                            assert d["state"] == "done", d
                            break
                return lines, said

    lines, said = asyncio.run(run())
    assert any(line.startswith("click") for line in lines)
    assert any(line.startswith("type") for line in lines)


@asynccontextmanager
async def _session(cfg, mode, target_app="FixtureApp", **create):
    hub = Hub(cfg, owner_token=APP_OWNER_TOKEN)  # the app that started the brain
    with socket_dir() as tmp:
        async with ws_connection(hub.websocket, tmp + "/ws") as ws:
            await _send(
                ws,
                "session.create",
                mode=mode,
                modes=["background"],
                target_app=target_app,
                **create,
                **owner_fields(),
            )
            await ws.send(_frame())
            async with asyncio.timeout(5):
                while not hub.sessions:
                    await asyncio.sleep(0.01)
            yield ws, next(iter(hub.sessions))


def test_a_new_user_with_no_key_can_still_try_scroll_down(monkeypatch):
    """The app starts on Qwen with no key: the practice page's rehearsal needs no model."""
    monkeypatch.delenv("DASHSCOPE_API_KEY", raising=False)

    async def run():
        cfg = Config(provider="dashscope:qwen3.8-omni-flash", decider="local")
        async with _session(cfg, "background", target_app=None, rehearsal=True) as (ws, _):
            await _send(ws, "input.text.append", text="scroll down")
            lines = []
            async with asyncio.timeout(10):
                while True:
                    ev = json.loads(await ws.recv())
                    assert ev["type"] != "error", ev
                    if ev["type"] == "computer.commands":
                        lines += [c["line"] for c in ev["data"]["cmds"]]
                        done = [dict(cmd_id=c["cmd_id"], at=1, ok=True) for c in ev["data"]["cmds"]]
                        await _send(ws, "computer.command.results", results=done)
                    elif ev["type"] == "task.updated" and ev["data"]["state"] in ("done", "stopped"):
                        assert ev["data"]["state"] == "done", ev
                        break
            assert any(line.startswith("scroll") for line in lines), lines

    asyncio.run(run())


@pytest.mark.parametrize("mode", ["background"])
def test_scripted_model_never_acts_without_a_target_app(mode):
    """Demo picked: the scripted click and typing must not reach a real app without a declared target."""

    async def run():
        async with _session(Config(provider="fake:demo", decider="local"), mode, target_app=None) as (ws, s):
            await _send(ws, "input.text.append", text="hi")
            async with asyncio.timeout(5):
                while True:
                    ev = json.loads(await ws.recv())
                    assert ev["type"] != "computer.commands", ev
                    if ev["type"] == "error":
                        assert ev["data"]["code"] == "dry_run_only", ev
                        assert "only runs against a declared target app" in ev["data"]["message"]
                        break
            # The MCP/control path and a per-task provider override are refused too.
            with pytest.raises(DryRunOnly):
                await s.call("run_task", text="hi", mode=mode)
            assert s.job is None and s.mode == mode

    asyncio.run(run())


def test_a_rehearsal_runs_the_scripted_model_without_a_target_and_reports_done():
    """First look and the self-test: the client says it posts nothing."""

    async def run():
        cfg = Config(provider="fake:demo", decider="local")
        async with _session(cfg, "background", target_app=None, rehearsal=True) as (ws, s):
            await _send(ws, "input.text.append", text="show me a dry run")
            lines = []
            async with asyncio.timeout(20):
                while True:
                    ev = json.loads(await ws.recv())
                    assert ev["type"] != "error", ev
                    if ev["type"] == "computer.commands":
                        lines += [c["line"] for c in ev["data"]["cmds"]]
                        done = [dict(cmd_id=c["cmd_id"], at=1, ok=True) for c in ev["data"]["cmds"]]
                        await _send(ws, "computer.command.results", results=done)
                    elif ev["type"] == "task.updated" and ev["data"]["state"] in ("done", "stopped"):
                        assert ev["data"]["state"] == "done", ev
                        break
            assert any(line.startswith("click") for line in lines), lines
            assert s.rehearsal and s.target_app is None

    asyncio.run(run())


@pytest.mark.parametrize("value", [1, "true", None])
def test_rehearsal_must_be_a_boolean(value):
    async def run():
        s = Session(Config())
        try:
            with pytest.raises(ValueError, match="invalid rehearsal"):
                await s.create({"modes": ["background"], "rehearsal": value})
        finally:
            s.tasks.close()

    asyncio.run(run())


def test_per_task_scripted_provider_runs_in_background_with_a_target():
    async def run():
        async with _session(Config(provider="dashscope:qwen3.8-omni-flash", decider="local"), "background") as (_, s):
            await s.call("run_task", text="hi", provider="fake:demo")
            assert s.job is not None

    asyncio.run(run())


def test_scripted_sink_refuses_each_line_outside_dry_run():
    """Defence in depth: even if the mode changed mid-task, scripted lines stay unsent."""
    s = Session(Config())
    s.mode = "background"
    res = asyncio.run(WireSink(s, scripted=True).execute(parse_line("click 640 360"), None))
    assert res.error == "dry_run_only"
    s.tasks.close()


def test_serve_explains_a_busy_port_on_any_platform(monkeypatch, capsys):
    import errno

    import rafi.server as server

    async def busy(*args, **kwargs):
        raise OSError(errno.EADDRINUSE, "address already in use")

    monkeypatch.setattr(server, "serve", busy)
    assert main(["serve", "--port", "8799", "--provider", "fake:demo"]) == 2
    assert "port 8799 is already in use" in capsys.readouterr().err


def test_cli_refuses_live_with_scripted_model(capsys):
    assert main(["run", "--live", "--yes-live", "--provider", "fake:demo", "--text", "hi", "--no-tap"]) == 2
    assert "only runs against a declared target app" in capsys.readouterr().out


def test_cli_live_without_a_terminal_aborts_cleanly(monkeypatch, capsys):
    """--live with no terminal for the confirmation aborts instead of raising EOFError."""

    def no_tty(prompt=""):
        raise EOFError

    def fail_run(*args, **kwargs):
        raise AssertionError("_run_async should not be reached without a terminal")

    monkeypatch.setattr("builtins.input", no_tty)
    monkeypatch.setattr("rafi.cli._run_async", fail_run)
    assert main(["run", "--live", "--provider", "openai:gpt-test", "--text", "hi"]) == 2
    assert "no terminal" in capsys.readouterr().out
