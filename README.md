# Rafi (OpenAI-Compatible Full-Duplex Desktop Agent)

Real-time multimodal desktop agent combining continuous screen capture, on-device speech recognition, and streaming OpenAI-compatible vision models.

## Install

```bash
uv venv --python 3.13 .venv
uv pip install --python .venv/bin/python -e ".[dev,voice,local-stt]"
```

## Build macOS App

```bash
RAFI_SIGNING=stable app/scripts/bundle.sh
open app/build/Rafi.app
```

## Usage

```bash
# Check permissions, keys, and speech model
../run_rafi.py doctor

# Install local Whisper model
../run_rafi.py speech-model install whisper:turbo

# Benchmark OpenAI-compatible provider latency and grounding
.venv/bin/python ../bench_providers.py dashscope:deepseek-v4.1-flash-1017
```

## Config

Edit `~/.config/rafi/config.toml`:
- `provider`: `dashscope:deepseek-v4.1-flash-1017` | `deepseek:deepseek-flash` | `deepinfra:...` | `fireworks:...` | `baseten:...` | `openrouter:...` | `openai-compatible:...`
- `live_provider`: `dashscope-live:deepseek-v4.1-flash-1017` | `deepseek-live:deepseek-flash` | `deepinfra-live:...` | `fireworks-live:...` | `baseten-live:...` | `openrouter-live:...` | `compat-live:<vendor>:<model>`
- `decider`: `local` (offline zero-latency safety gate)
- `stt`: `whisper:turbo` | `whisper:small` | `deepseek:asr` | `openai:gpt-4o-mini-transcribe`
- `stt_language`: ISO 639-1 code (e.g. `ru`, `en`)

## Project Structure

```
src/rafi/
├── act/        # Native OS mouse, keyboard, and Accessibility execution
├── audio/      # VAD, early transcription, local ONNX Whisper STT
├── brain/      # Streaming line-by-line planner loop
├── capture/    # Continuous ScreenCaptureKit frame ring buffer
├── live/       # Full-duplex LiveAgent and OpenAICompatLiveBackend
├── providers/  # OpenAI-compatible, DashScope, DeepSeek, DeepInfra, Fireworks, Baseten, OpenRouter
├── safety/     # Local deterministic safety gate and kill switch
└── server/     # Local WebSocket hub and session coordinator
app/            # Native Swift/SwiftUI macOS menu-bar application
```

## Tests

```bash
.venv/bin/pytest tests/test_openai_compat_live.py tests/test_key_vendor_aliases.py tests/test_live*.py -v
```

## License

MIT
