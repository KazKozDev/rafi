"""The three engines (Qwen Omni, Gemini Live, Gemma 4 on this computer): what
each one is built from, and Gemma through a fake Ollama on 127.0.0.1."""

from __future__ import annotations

import array
import asyncio
import json
import math
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from rafi.config import Config, load_config
from rafi.live import LIVE_VENDORS, make_backend, make_grounder
from rafi.live.ollama import OllamaLiveBackend, lines_for, written_call
from rafi.providers import VENDORS, get_provider
from rafi.providers.base import Frame, Message, ProviderError
from rafi.safety.egress import is_local

FRAME = Frame(b"\xff\xd8jpeg", 321, 201, 0.0)
TAGS = {"models": [{"name": "gemma4:31b-cloud"}, {"name": "gemma4:a-deaf"}, {"name": "gemma4:e4b"}, {"name": "qwen3"}]}


class FakeServer:
    """Loopback HTTP server. `routes[(method, path)]` -> callable(body) ->
    (status, content_type, bytes). Records every request."""

    def __init__(self):
        self.requests: list[dict] = []
        self.routes: dict = {}
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def _serve(self, method):
                n = int(self.headers.get("content-length") or 0)
                raw = self.rfile.read(n) if n else b""
                body = json.loads(raw) if raw[:1] == b"{" else None
                outer.requests.append(
                    {"method": method, "path": self.path, "headers": dict(self.headers), "body": body}
                )
                route = outer.routes.get((method, self.path))
                status, ctype, data = route(body) if route else (404, "application/json", b'{"error":"nope"}')
                self.send_response(status)
                self.send_header("content-type", ctype)
                self.send_header("content-length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_GET(self):
                self._serve("GET")

            def do_POST(self):
                self._serve("POST")

            def log_message(self, *a):
                pass

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()


@pytest.fixture
def server():
    s = FakeServer()
    yield s
    s.close()


def sse(*events) -> tuple[int, str, bytes]:
    text = "".join(f"data: {json.dumps(e)}\n\n" for e in events) + "data: [DONE]\n\n"
    return 200, "text/event-stream", text.encode()


def collect(provider, **kw) -> str:
    async def go():
        return "".join([t async for t in provider.stream([Message("user", "click Apply")], **kw)])

    return asyncio.run(go())


@pytest.fixture
def ollama(server, tmp_path):
    """A fake Ollama: replies are popped from `replies`, newest first call first."""
    server.replies = []
    server.routes[("GET", "/api/tags")] = lambda body: as_json(TAGS)
    server.routes[("POST", "/api/show")] = lambda body: as_json(
        {"capabilities": ["vision", "tools"] + ["audio"] * (body["model"] != "gemma4:a-deaf")}
    )
    server.routes[("POST", "/v1/audio/transcriptions")] = lambda body: as_json({"text": " open Safari "})
    server.routes[("POST", "/api/chat")] = lambda body: as_json(
        {"message": server.replies.pop(0) if body["messages"] else {}}
    )
    server.routes[("POST", "/v1/chat/completions")] = lambda body: sse(
        {"choices": [{"delta": {"content": server.replies.pop(0)}}]}
    )
    return server


def as_json(data):
    return 200, "application/json", json.dumps(data).encode()


def ollama_cfg(server, tmp_path, more="") -> Config:
    conf = tmp_path / "c.toml"
    conf.write_text(f'[base_urls]\nollama = "{server.url}/v1"\n' + more)
    return load_config(conf)


# ------------------------------------------------------------- three engines
def test_only_the_three_engines_can_be_chosen():
    assert {v for v in LIVE_VENDORS.values()} == {"qwen", "gemini", "ollama", "fake"}
    assert {v.split("-")[0] for v in VENDORS} == {"dashscope", "gemini", "google", "ollama", "fake"}
    for gone in ("openai:gpt-6-luna", "openrouter:x/y", "anthropic:claude-haiku-5-5", "chatgpt:"):
        with pytest.raises(ValueError, match="unknown"):
            get_provider(gone, Config())
        with pytest.raises(ValueError, match="unknown"):
            make_backend(gone, Config())


@pytest.mark.parametrize(
    ("live", "name", "grounder"),
    [
        ("qwen:qwen3.8-omni-flash-realtime", "qwen-realtime:", "dashscope:"),
        ("gemini-live:gemini-live-1", "gemini-live:", "gemini-computer-use:"),
        ("ollama:gemma4", "ollama:", "ollama:"),
    ],
)
def test_the_screen_stays_with_the_engine_whatever_keys_there_are(monkeypatch, live, name, grounder):
    for env in ("DASHSCOPE_API_KEY", "GEMINI_API_KEY"):
        monkeypatch.setenv(env, "k")
    cfg = Config()
    assert make_backend(live, cfg).name.startswith(name)
    assert make_grounder(cfg, live).spec.startswith(grounder)


def test_gemma_keeps_every_job_on_this_computer():
    cfg = Config(provider="ollama:gemma4")
    assert is_local("provider", cfg.provider, cfg) and is_local("live provider", "ollama:gemma4", cfg)
    assert is_local("decider", cfg.decider, cfg)
    assert is_local("provider", make_grounder(cfg, "ollama:gemma4").spec, cfg)


def test_a_config_that_names_removed_companies_still_loads(tmp_path):
    conf = tmp_path / "c.toml"
    conf.write_text(
        'provider = "dashscope:qwen3.8-omni-flash"\nallowed_providers = ["openrouter", "openai:gpt-6-luna"]\n'
        'codex_effort = "low"\n[base_urls]\nopenrouter = "https://openrouter.ai/api/v1"\nvllm = "http://localhost:8000/v1"\n'
    )
    assert load_config(conf).provider == "dashscope:qwen3.8-omni-flash"


# ------------------------------------------------------------------- Ollama
def test_gemma4_means_the_one_that_hears_and_is_here(ollama, tmp_path):
    ollama.replies = ["click 1 2\n"]
    p = get_provider("ollama:gemma4", ollama_cfg(ollama, tmp_path))
    assert collect(p, images=[FRAME]) == "click 1 2\n"
    body = ollama.requests[-1]["body"]
    assert body["model"] == "gemma4:e4b"
    assert body["reasoning_effort"] == "none" and body["think"] is False


def test_a_bigger_gemma_does_not_replace_the_advised_one(ollama, tmp_path):
    ollama.routes[("GET", "/api/tags")] = lambda body: as_json(
        {"models": [{"name": "gemma4:12b-mlx"}, {"name": "gemma4:e4b-mlx"}]}
    )
    ollama.replies = ["ok"]
    collect(get_provider("ollama:gemma4", ollama_cfg(ollama, tmp_path)))
    assert ollama.requests[-1]["body"]["model"] == "gemma4:e4b-mlx"


def test_a_missing_gemma_a_cloud_tag_and_a_closed_ollama_say_what_to_do(ollama, tmp_path):
    cfg = ollama_cfg(ollama, tmp_path)
    ollama.routes[("GET", "/api/tags")] = lambda body: as_json({"models": [{"name": "gemma4:31b-cloud"}]})
    with pytest.raises(ProviderError, match="ollama pull gemma4"):
        collect(get_provider("ollama:gemma4", cfg))
    with pytest.raises(ProviderError, match="not on this computer"):
        collect(get_provider("ollama:gemma4:31b-cloud", cfg))
    ollama.routes.clear()
    with pytest.raises(ProviderError, match="Ollama is not running"):
        collect(get_provider("ollama:gemma4", cfg))


def test_ollama_think_can_be_kept_on(ollama, tmp_path):
    cfg = ollama_cfg(ollama, tmp_path, '[ollama]\nthink = ["gemma4:e4b"]\n')
    for model, thinks in (("gemma4:e4b", True), ("gemma4:12b", False)):
        ollama.replies = ["ok"]
        collect(get_provider(f"ollama:{model}", cfg))
        assert ("think" not in ollama.requests[-1]["body"]) is thinks


def test_ollama_think_config_is_validated(tmp_path):
    conf = tmp_path / "c.toml"
    conf.write_text('[ollama]\nthink = "yes"\n')
    with pytest.raises(ValueError, match="ollama.think"):
        load_config(conf)
    conf.write_text("[ollama]\nthinking = true\n")
    with pytest.raises(ValueError, match="unknown keys"):
        load_config(conf)


@pytest.mark.parametrize(
    ("reply", "place"),
    [('```json\n[{"box_2d": [500, 250, 500, 750], "label": "x"}]\n```', (160, 100)), ("[]", None), ("no idea", None)],
)
def test_gemma_finds_an_element_by_its_box(ollama, tmp_path, reply, place):
    ollama.replies = [reply]
    grounder = make_grounder(ollama_cfg(ollama, tmp_path), "ollama:gemma4")
    assert asyncio.run(grounder.locate("Send", FRAME)) == place


# --------------------------------------------------------------- Gemma Live
@pytest.mark.parametrize(
    ("name", "args", "lines"),
    [
        ("click", {"target": 'the "Send" button'}, ['click @"the \\"Send\\" button"']),
        ("type_text", {"text": "a\nb", "enter": True}, ['type "a\\nb"', "press enter"]),
        ("press_key", {"key": "cmd + l"}, ["press cmd+l"]),
        ("open_app", {"name": "Safari"}, ['open "Safari"']),
        ("quit_app", {"name": "Safari"}, ['quit "Safari"']),
        ("scroll", {"direction": "Up"}, ["press pageup"]),
        ("click", {}, None),
        ("format_disk", {"target": "x"}, None),
    ],
)
def test_simple_tools_become_act_lines(name, args, lines):
    assert lines_for(name, args) == lines


def test_a_call_written_as_text_is_still_a_call():
    names = ["type_text", "scroll"]
    assert written_call('type_text{text:<|"|>hi: you<|"|>,enter:true}', names) == (
        "type_text",
        {"text": "hi: you", "enter": True},
    )
    assert written_call("scroll{direction:down}", names) is None  # not readable: never guessed
    assert written_call('rm{path:<|"|>/<|"|>}', names) is None
    assert written_call("I will scroll (down) now.", names) is None


def tone(seconds, rate=24_000):
    return array.array("h", (int(9000 * math.sin(i / 17)) for i in range(int(seconds * rate)))).tobytes()


def test_gemma_hears_acts_and_answers(ollama, tmp_path):
    call = {"function": {"name": "open_app", "arguments": {"name": "Safari"}}}
    ollama.replies = [{"content": "", "tool_calls": [call]}, {"content": "Opened."}]

    async def run():
        live = make_backend("ollama:gemma4", ollama_cfg(ollama, tmp_path))
        await live.connect("system", [])
        await live.send_frame(FRAME)
        sound = tone(0.6) + bytes(2 * 24_000)
        for i in range(0, len(sound), 1920):
            await live.send_audio(sound[i : i + 1920], 24_000)
        seen = []
        async with asyncio.timeout(10):
            async for ev in live.events():
                seen.append(ev)
                if ev.kind == "tool_call":
                    await live.send_tool_result(ev.call_id, ev.name, {"ok": True}, FRAME)
                if ev.kind == "transcript_out":
                    break
        await live.close()
        return live.model, seen

    model, seen = asyncio.run(run())
    assert model == "gemma4:e4b"
    assert [e.active for e in seen if e.kind == "activity"] == [True, False]
    assert [e.text for e in seen if e.kind == "transcript_in"] == ["open Safari"]
    assert [(e.name, e.args) for e in seen if e.kind == "tool_call"] == [("act", {"lines": ['open "Safari"']})]
    assert seen[-1].text == "Opened."
    chat = [r["body"] for r in ollama.requests if r["path"] == "/api/chat"][-1]["messages"]
    assert chat[-2]["tool_name"] == "open_app"  # answered under the name the model used
    assert "open Safari" in chat[-1]["content"] and chat[-1]["images"] == [FRAME.b64()]
    assert sum("images" in m for m in chat) == 1  # only the newest screen


def test_a_broken_ollama_ends_the_turn_with_an_error(ollama, tmp_path):
    ollama.routes[("POST", "/api/chat")] = lambda body: (500, "text/plain", b"no memory")

    async def run():
        live = OllamaLiveBackend("gemma4:e4b", base_url=ollama.url + "/v1")
        await live.send_text("hi")
        events = live.events()
        got = [await anext(events), await anext(events)]
        await live.close()
        return got

    error, end = asyncio.run(run())
    assert error.kind == "error" and "HTTP 500" in error.text and end.kind == "turn_complete"


# ----------------------------------------------------------------- DashScope
def test_reasoning_effort_reaches_dashscope_only_when_set():
    hi = [Message("user", "hi")]
    body = get_provider("dashscope:qwen3.8-omni-flash", Config()).payload(hi, [], 10)
    assert "reasoning_effort" not in body and body["enable_thinking"] is False
    body = get_provider("dashscope:qwen3.8-omni-flash", Config(reasoning_effort=" none ")).payload(hi, [], 10)
    assert body["reasoning_effort"] == "none"


def test_a_cloned_repo_config_cannot_set_reasoning_effort(tmp_path, monkeypatch, capsys):
    import rafi.config as config

    repo = tmp_path / "repo"
    repo.mkdir()
    monkeypatch.setattr(config, "CONFIG_PATHS", [tmp_path / "none.toml", config.CWD_CONFIG])
    monkeypatch.chdir(repo)
    monkeypatch.delenv("RAFI_REASONING_EFFORT", raising=False)
    (repo / "rafi.toml").write_text('reasoning_effort = "high"\nmax_turns = 7\n', encoding="utf-8")
    cfg = config.load_config()
    assert cfg.reasoning_effort == "" and cfg.max_turns == 7
    assert "reasoning_effort" in capsys.readouterr().err
    # The user's own config (or --config) and the real environment still set it.
    assert config.load_config(repo / "rafi.toml").reasoning_effort == "high"
    monkeypatch.setenv("RAFI_REASONING_EFFORT", "none")
    assert config.load_config().reasoning_effort == "none"
