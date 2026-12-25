"""doctor must not say "All good" when the selected local provider cannot serve a model."""

import httpx
import pytest

from rafi import cli
from rafi.cli import doctor_fixes, main
from rafi.config import Config

ALL_OK = [
    ("Screen Recording", "ok", ""),
    ("Input Monitoring", "ok", ""),
    ("Post events", "ok", ""),
    ("Accessibility", "ok", ""),
    ("Microphone", "ok", ""),
]
MODELS = {"object": "list", "data": [{"id": "m"}]}


def _clear_keys(monkeypatch):
    for name in (
        "DASHSCOPE_API_KEY",
        "GEMINI_API_KEY",
        "GOOGLE_API_KEY",
        "TYPESAFE_API_KEY",
    ):
        monkeypatch.delenv(name, raising=False)


def _doctor(monkeypatch, capsys, tmp_path, provider: str, handler) -> str:
    """Run `rafi doctor` end to end with the OS checks stubbed and the local servers mocked."""
    _clear_keys(monkeypatch)
    # Voice is set up (its default needs this key), so only the planner is checked.
    monkeypatch.setenv("DASHSCOPE_API_KEY", "x")
    monkeypatch.chdir(tmp_path)
    toml = tmp_path / "rafi.toml"
    toml.write_text(f'provider = "{provider}"\ndecider = "local"\n')
    real = cli._local_servers
    monkeypatch.setattr(cli, "_local_servers", lambda cfg: real(cfg, transport=httpx.MockTransport(handler)))
    monkeypatch.setattr(cli, "_perm_checks", lambda: ALL_OK)
    monkeypatch.setattr(cli, "app_selection", lambda: (None, None))
    monkeypatch.setattr(cli, "_port_open", lambda host, port: True)
    monkeypatch.setattr(cli, "pointer_check", lambda cfg: ("ok", None))
    assert main(["doctor", "--config", str(toml)]) == 0
    return capsys.readouterr().out


def _answer(response):
    def handler(request: httpx.Request) -> httpx.Response:
        if isinstance(response, Exception):
            raise response
        return response

    return handler


BROKEN = {
    "refused": httpx.ConnectError("connection refused"),
    "http 503": httpx.Response(503, text="Service Unavailable"),
    "no models": httpx.Response(200, json={"object": "list", "data": []}),
    "null models": httpx.Response(200, json={"object": "list", "data": None}),
    "not json": httpx.Response(200, text="<html>not a model server</html>"),
}


@pytest.mark.parametrize("case", sorted(BROKEN))
def test_doctor_flags_selected_local_provider_that_cannot_serve(monkeypatch, capsys, tmp_path, case):
    out = _doctor(monkeypatch, capsys, tmp_path, "ollama:fixture", _answer(BROKEN[case]))
    assert "All good" not in out
    assert "To fix (1):" in out
    assert "The configured model ollama:fixture" in out


def test_doctor_all_good_when_selected_local_provider_lists_models(monkeypatch, capsys, tmp_path):
    out = _doctor(monkeypatch, capsys, tmp_path, "ollama:fixture", lambda request: httpx.Response(200, json=MODELS))
    assert "All good" in out


def test_doctor_fix_for_unreachable_local_provider_with_a_key_for_another(monkeypatch):
    _clear_keys(monkeypatch)
    monkeypatch.setenv("DASHSCOPE_API_KEY", "x")
    fixes = doctor_fixes(ALL_OK, {"dashscope"}, set(), Config(provider="ollama:gemma4", decider="local"))
    assert len(fixes) == 1 and "ollama serve" in fixes[0] and "--provider dashscope:" in fixes[0]


def test_local_servers_with_no_models_are_not_up():
    local = [
        ("ollama", "reachable at http://127.0.0.1:11434/v1 (0 models)"),
    ]
    assert cli._local_up(local) == set()
    assert cli._local_up([("ollama", "reachable at http://127.0.0.1:11434/v1 (2 models)")]) == {"ollama"}
