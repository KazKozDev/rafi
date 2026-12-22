"""public #1220: a planner on this computer keeps every job on this computer.

With Ollama (or another loopback server) as the planner, an OpenAI key that
happens to be in the environment must not send frames to the default OpenAI
safety checker.
Only a job the user named (config file, RAFI_* variable or flag) may
go to a hosted model.
"""

import asyncio
import os

import pytest

from rafi import config as config_mod
from rafi.config import Config, load_config
from rafi.safety import egress

HOSTED_DECIDER = Config().decider


@pytest.fixture
def env(monkeypatch, tmp_path):
    """No user config, no RAFI_/RAFI_ variables; an OpenAI key set."""
    for name in list(os.environ):
        if name.startswith(("RAFI_", "RAFI_")):
            monkeypatch.delenv(name)
    monkeypatch.setattr(config_mod, "CONFIG_PATHS", [tmp_path / "none.toml"])
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("OPENAI_API_KEY", "sk-test-not-real")
    return monkeypatch


def test_defaults_are_hosted():
    # The premise: without this fix, both jobs would go to OpenAI.
    assert HOSTED_DECIDER.startswith("openai:")


@pytest.mark.parametrize("provider", ["ollama:qwen3-vl:8b", "lmstudio:m", "vllm:m", "openai-compatible:m"])
def test_a_local_planner_keeps_the_safety_check_local(env, provider):
    if provider.startswith("openai-compatible"):
        env.setenv("RAFI_OPENAI_COMPATIBLE_BASE_URL", "http://127.0.0.1:9000/v1")
    cfg = load_config(overrides={"provider": provider})
    assert cfg.decider == "local"
    assert len(cfg.kept_local) == 1
    assert f"instead of {HOSTED_DECIDER}" in cfg.kept_local[0]


def test_a_hosted_planner_changes_nothing(env):
    cfg = load_config(overrides={"provider": "openrouter:google/gemini-3.1-flash-lite"})
    assert (cfg.decider, cfg.kept_local) == (HOSTED_DECIDER, [])


def test_ollama_on_another_host_is_not_local(env):
    env.setenv("RAFI_ALLOW_CLEARTEXT_BASE_URL", "1")
    env.setenv("RAFI_OLLAMA_BASE_URL", "http://gpu-box.lan:11434/v1")
    cfg = load_config(overrides={"provider": "ollama:m"})
    assert (cfg.decider, cfg.kept_local) == (HOSTED_DECIDER, [])


def test_a_flag_names_the_job(env):
    cfg = load_config(overrides={"provider": "ollama:m", "decider": HOSTED_DECIDER})
    assert (cfg.decider, cfg.kept_local) == (HOSTED_DECIDER, [])


def test_a_variable_names_the_job(env):
    env.setenv("RAFI_DECIDER", "anthropic:claude-haiku-5-5")
    cfg = load_config(overrides={"provider": "ollama:m"})
    assert cfg.decider == "anthropic:claude-haiku-5-5"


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

    cfg = load_config(overrides={"provider": "ollama:m"})
    notes = serve_notes(cfg)
    assert notes[:1] == cfg.kept_local
    assert not any("safety checker" in n and "has no key" in n for n in notes)
