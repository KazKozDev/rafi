"""Validate the request before starting a CLI session, including in dry-run mode."""

from unittest.mock import AsyncMock, Mock

import pytest

from rafi import cli


@pytest.mark.parametrize("args", [[], ["--text", ""], ["--text", " \t\n"], ["--live", "--text", "  "]])
def test_empty_run_stops_before_confirmation_or_session_setup(monkeypatch, capsys, args):
    start = AsyncMock(return_value=0)
    confirm = Mock(return_value="live")
    monkeypatch.setattr(cli, "_run_async", start)
    monkeypatch.setattr("builtins.input", confirm)

    assert cli.main(["run", "--provider", "ollama:test", *args]) == 2
    assert "pass --text" in capsys.readouterr().out
    confirm.assert_not_called()
    start.assert_not_awaited()


def test_text_request_reaches_session_setup_unchanged(monkeypatch):
    start = AsyncMock(return_value=0)
    monkeypatch.setattr(cli, "_run_async", start)

    assert cli.main(["run", "--provider", "fake:demo", "--text", "  keep spaces  "]) == 0
    start.assert_awaited_once()
    request, _ = start.await_args.args
    assert request.text == "  keep spaces  "
