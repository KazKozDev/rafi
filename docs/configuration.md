# Configuration

The Mac app sets the model, the voice and the shortcuts in its own Settings. The rest is in `~/.config/rafi/config.toml`:

| Option | Default | What it does |
|---|---|---|
| `provider` | `dashscope:qwen3.8-omni-flash` | The planner: `dashscope:…`, `gemini:gemini-3.5-flash-lite` or `ollama:gemma4` |
| `live_provider` | `qwen:qwen3.8-omni-flash-realtime` | The model that listens and speaks: also `gemini-live:gemini-live-1` or `ollama:gemma4` |
| `live_executor` | `tools` | Who acts, see below |
| `grounder` | empty | Finds elements on the screen. Empty: the Live engine's own finder. `lfm3:computer-use`: on this computer first (run `make grounder`, 2.2 GB on disk and about as much memory), then the engine's own |
| `decider` | `local` | `local` is the offline safety gate |
| `stt_language` | empty: detect | The language you speak, as an ISO 639-1 code: `en`, `ru` |

## Who acts: `live_executor`

- `tools`: the Live model acts through tool calls.
- `stream`: Live listens and speaks; `provider` writes command lines that run at once, on numbered elements.
- `realtime`: Live listens and speaks, and the same Qwen realtime model acts over a second connection: one conversation per task, one action per look at the screen. Needs a DashScope key.
