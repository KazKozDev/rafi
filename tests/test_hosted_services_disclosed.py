"""Every hosted service the brain sends to is disclosed.

The safety check can go to another company than the planner, so:

- session.created reports the safety check next to the planner, so the app
  (and the Windows and Linux clients) can name every company the brain
  sends screen or text to;
- `serve --only-named-hosted` (the Windows client's bundled brain, which
  keeps the shell's keys) uses a hosted safety check only when the user
  named one;
- a brain the app started says "paste it in Settings > Intelligence" for a missing
  key: a variable never reaches it.
"""

import asyncio
import json
import os
from pathlib import Path

import pytest

from rafi import cli
from rafi import config as config_mod
from rafi import server as server_mod
from rafi.config import Config
from rafi.server.dispatch import MissingKey

HOSTED_DECIDER = "structured:dashscope:qwen3.8-omni-flash"
PLANNER = "gemini:gemini-3.5-flash-lite"


@pytest.fixture
def env(monkeypatch, tmp_path):
    """No user config, no RAFI_/RAFI_ variables; DashScope and Gemini keys set."""
    for name in list(os.environ):
        if name.startswith(("RAFI_", "RAFI_")):
            monkeypatch.delenv(name)
    monkeypatch.setattr(config_mod, "CONFIG_PATHS", [tmp_path / "none.toml"])
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("DASHSCOPE_API_KEY", "sk-test-not-real")
    monkeypatch.setenv("GEMINI_API_KEY", "sk-ant-test-not-real")
    return monkeypatch


def serve_config(env, *argv):
    """The Config `rafi serve ARGV` would listen with (the server is not started)."""
    seen = {}

    async def fake_serve(host, port, cfg):
        seen["cfg"] = cfg

    env.setattr(server_mod, "serve", fake_serve)
    args = cli.build_parser().parse_args(["serve", "--provider", PLANNER, *argv])
    assert args.func(args) in (None, 0)
    return seen["cfg"]


@pytest.mark.parametrize("flags", [[], ["--only-named-hosted"]])
def test_a_key_in_the_shell_alone_picks_no_hosted_check(env, flags):
    cfg = serve_config(env, *flags)
    assert (cfg.provider, cfg.decider) == (PLANNER, "local")


def test_only_named_hosted_keeps_what_the_user_named(env):
    env.setenv("RAFI_DECIDER", "structured:gemini:gemini-3.5-flash-lite")
    cfg = serve_config(env, "--only-named-hosted")
    assert cfg.decider == "structured:gemini:gemini-3.5-flash-lite"
    assert cfg.kept_local == []


def test_only_named_hosted_keeps_the_config_files_choice(env, tmp_path):
    path = tmp_path / "config.toml"
    path.write_text(f'decider = "{HOSTED_DECIDER}"\n')
    env.setattr(config_mod, "CONFIG_PATHS", [path])
    cfg = serve_config(env, "--only-named-hosted")
    assert cfg.decider == HOSTED_DECIDER


def test_the_linux_appimage_starts_its_brain_with_only_named_hosted():
    app_run = (Path(__file__).resolve().parents[1] / "clients/linux/packaging/AppRun").read_text()
    code = [ln.strip() for ln in app_run.splitlines() if not ln.strip().startswith("#")]
    assert "( brain --only-named-hosted ) &" in code
    assert 'brain) shift; brain "$@" ;;' in code  # `Rafi.AppImage brain` by hand: unchanged


def test_session_created_reports_the_safety_check():
    from jsonschema import Draft202012Validator

    from rafi.server.session import Session

    spec = json.loads((Path(__file__).resolve().parents[1] / "protocol" / "rafi-protocol.v1.json").read_text())

    class WS:
        def __init__(self):
            self.sent = []

        async def send(self, msg):
            self.sent.append(json.loads(msg))

    async def created():
        ws = WS()
        cfg = Config(provider="fake:demo", decider=HOSTED_DECIDER)
        await Session(cfg, ws=ws).create({"mode": "background", "modes": ["background"]})
        return next(e for e in ws.sent if e["type"] == "session.created")

    ev = asyncio.run(created())
    assert ev["data"]["decider"] == HOSTED_DECIDER
    assert "stt" not in ev["data"] and "voice_local" not in ev["data"]  # speech-to-text reports are gone
    assert not list(Draft202012Validator(spec).iter_errors(ev)), ev


def test_missing_key_points_the_apps_brain_at_settings(monkeypatch):
    monkeypatch.delenv("RAFI_APP_KEYS", raising=False)
    by_hand = str(MissingKey("gemini", "GEMINI_API_KEY"))
    assert by_hand == "No key for Gemini. Add it in Settings > Intelligence, or export GEMINI_API_KEY=<your key>."
    monkeypatch.setenv("RAFI_APP_KEYS", "")  # the app started this brain, with no key saved
    from_app = str(MissingKey("gemini", "GEMINI_API_KEY"))
    assert from_app == "No key for Gemini. Paste it in Settings > Intelligence."
    assert "GEMINI_API_KEY" not in from_app
