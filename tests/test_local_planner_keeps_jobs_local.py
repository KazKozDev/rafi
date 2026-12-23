"""A planner on this computer keeps every job on this computer.

The default safety check is the offline one. A hosted one is used only when
named, and with Ollama as the planner an unnamed one is brought back here.
Only a job the user named (config file, RAFI_* variable or flag) may
go to a hosted model.
"""

import os

import pytest

from rafi import config as config_mod
from rafi.config import Config, load_config
from rafi.safety import egress

HOSTED_DECIDER = "structured:dashscope:qwen3.8-omni-flash"


@pytest.fixture
def env(monkeypatch, tmp_path):
    """No user config, no RAFI_/RAFI_ variables; a DashScope key set."""
    for name in list(os.environ):
        if name.startswith(("RAFI_", "RAFI_")):
            monkeypatch.delenv(name)
    monkeypatch.setattr(config_mod, "CONFIG_PATHS", [tmp_path / "none.toml"])
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("DASHSCOPE_API_KEY", "sk-test-not-real")
    return monkeypatch


def test_the_default_safety_check_is_local(env):
    cfg = load_config()
    assert (cfg.decider, cfg.kept_local) == ("local", [])


def test_a_local_planner_keeps_an_unnamed_safety_check_local(env):
    cfg = Config(provider="ollama:gemma4", decider=HOSTED_DECIDER)
    (note,) = egress.keep_local(cfg)
    assert cfg.decider == "local"
    assert f"instead of {HOSTED_DECIDER}" in note


def test_a_hosted_planner_changes_nothing(env):
    cfg = Config(provider="dashscope:qwen3.8-omni-flash", decider=HOSTED_DECIDER)
    assert egress.keep_local(cfg) == [] and cfg.decider == HOSTED_DECIDER


def test_ollama_on_another_host_is_not_local(env):
    env.setenv("RAFI_ALLOW_CLEARTEXT_BASE_URL", "1")
    env.setenv("RAFI_OLLAMA_BASE_URL", "http://gpu-box.lan:11434/v1")
    cfg = load_config(overrides={"provider": "ollama:m"})
    cfg.decider = HOSTED_DECIDER
    assert egress.keep_local(cfg) == [] and cfg.decider == HOSTED_DECIDER


def test_a_flag_names_the_job(env):
    cfg = load_config(overrides={"provider": "ollama:m", "decider": HOSTED_DECIDER})
    assert (cfg.decider, cfg.kept_local) == (HOSTED_DECIDER, [])


def test_a_variable_names_the_job(env):
    env.setenv("RAFI_DECIDER", "gemini:gemini-3.5-flash-lite")
    cfg = load_config(overrides={"provider": "ollama:m"})
    assert cfg.decider == "gemini:gemini-3.5-flash-lite"


def test_the_user_config_names_the_job(env, tmp_path):
    user = tmp_path / "user.toml"
    user.write_text(f'decider = "{HOSTED_DECIDER}"\n')
    env.setattr(config_mod, "CONFIG_PATHS", [user])
    cfg = load_config(overrides={"provider": "ollama:m"})
    assert cfg.decider == HOSTED_DECIDER


def test_a_cloned_repo_config_cannot_name_a_hosted_job(env, tmp_path, capsys):
    # ./rafi.toml may not pick the decider or stt (CWD_CONFIG_UNTRUSTED),
    # so it does not count as the user naming them either.
    (tmp_path / "rafi.toml").write_text(f'decider = "{HOSTED_DECIDER}"\n')
    env.setattr(config_mod, "CONFIG_PATHS", [tmp_path / "none.toml", config_mod.CWD_CONFIG])
    cfg = load_config(overrides={"provider": "ollama:m"})
    assert cfg.decider == "local"
    assert "ignoring decider" in capsys.readouterr().err


def test_named_and_kept_local_cannot_be_set_from_outside(env, tmp_path):
    user = tmp_path / "user.toml"
    user.write_text('named = ["decider"]\nkept_local = ["x"]\n')
    env.setattr(config_mod, "CONFIG_PATHS", [user])
    env.setenv("RAFI_NAMED", "decider")
    env.setenv("RAFI_KEPT_LOCAL", "x")
    cfg = load_config(overrides={"provider": "ollama:m"})
    assert "decider" not in cfg.named
    assert cfg.decider == "local"
    assert "x" not in cfg.kept_local


def test_a_local_decider_is_kept_even_unnamed(env):
    cfg = load_config(overrides={"provider": "ollama:m"})
    cfg.decider, cfg.named = "structured:ollama:m", frozenset()
    notes = egress.keep_local(cfg)
    assert cfg.decider == "structured:ollama:m"
    assert not any("safety check" in n for n in notes)


def test_the_logged_config_is_json(env):
    import json

    cfg = load_config(overrides={"provider": "ollama:m"})
    logged = json.loads(json.dumps(cfg.public_dict()))
    assert logged["named"] == ["provider"]
    assert logged["kept_local"] == cfg.kept_local


def test_the_brain_start_notes_say_what_was_kept_local(env):
    from rafi.cli import serve_notes

    cfg = Config(provider="ollama:m", decider=HOSTED_DECIDER)
    cfg.kept_local = egress.keep_local(cfg)
    notes = serve_notes(cfg)
    assert cfg.kept_local and notes[:1] == cfg.kept_local
    assert not any("safety checker" in n and "has no key" in n for n in notes)
