# Rafi (OpenAI-Compatible Full-Duplex Desktop Agent)

Real-time multimodal desktop agent combining continuous screen capture, live speech, and streaming OpenAI-compatible vision models.

## Install

```bash
uv venv --python 3.13 .venv
uv pip install --python .venv/bin/python -e ".[dev,voice]"
```

## Build macOS App

```bash
RAFI_SIGNING=stable app/scripts/bundle.sh
open app/build/Rafi.app
```

## Usage

```bash
# Check permissions and keys
../run_rafi.py doctor

# Benchmark OpenAI-compatible provider latency and grounding
.venv/bin/python ../bench_providers.py dashscope:deepseek-v4.1-flash-1017
```

## Live speech and screen

- **Live** streams the microphone and screen frames to the Live model you picked (OpenAI Realtime, Gemini Live, Gemini Duplex or Qwen Omni), with that company's key. Typed requests go to the same model in the same conversation; Gemini Duplex takes no text, so there they go to the planner. Instant commands ("scroll down") use no model.
- **Live opens when you need it.** While it is closed the Mac app listens for the name "Rafi" on this Mac (Apple's on-device recognition; Settings > Voice). The name, a typed request or the microphone button opens Live, and the words said while it connects are sent too. A few seconds after a spoken request is done Live closes by itself. A typed request opens it without the microphone and closes it as soon as it is answered; then nothing is sent until you type again or say the name.
- With Qwen Omni, Rafi checks the work: when the model stops, it is shown your request, what really ran and the screen, and goes on if a part is missing. When an app does not list its buttons, Qwen finds them on the screenshot (`grounder = "none"` turns that off).
- For 2 minutes after a spoken request you can go on without the name: the text of what you say goes to the planner's model, which answers whether it is meant for Rafi. If it is, Live opens again and knows what was done before. Esc twice or Stop ends this.
- Settings check a new key with its company before saving it. If the company cannot be reached, press Enter again to save the key anyway.
- Rafi moves the real mouse, clicks and types in any app, like a person. Touch the mouse while it is acting, or press Esc twice, and it stops. The first look in the setup only rehearses: it shows the step and touches nothing.
- Live timing in the HUD measures from the client's receipt of speech activity to the first successful input posting, excluding rehearsals. Provider activity can arrive later than actual speech onset. The FixtureApp benchmark measures from the audio waveform to acknowledgement, so the two readings use different endpoints.

## Config

Edit `~/.config/rafi/config.toml`:
- `provider`: `dashscope:deepseek-v4.1-flash-1017` | `deepseek:deepseek-flash` | `deepinfra:...` | `fireworks:...` | `baseten:...` | `openrouter:...` | `openai-compatible:...`
- `live_provider`: `openai-realtime:...` | `gemini-live:...` | `gemini-duplex:...` | `qwen-omni:...`
- `decider`: `local` (offline zero-latency safety gate)
- `stt_language`: the language you speak, as an ISO 639-1 code (e.g. `ru`, `en`)

## Project Structure

```
src/rafi/
├── act/        # Native OS mouse, keyboard, and Accessibility execution
├── audio/      # Microphone and WAV input, VAD, stop words
├── brain/      # Streaming line-by-line planner loop
├── capture/    # Continuous ScreenCaptureKit frame ring buffer
├── live/       # Full-duplex LiveAgent and its Live backends
├── providers/  # OpenAI-compatible, DashScope, DeepSeek, DeepInfra, Fireworks, Baseten, OpenRouter
├── safety/     # Local deterministic safety gate and kill switch
└── server/     # Local WebSocket hub and session coordinator
app/            # Native Swift/SwiftUI macOS menu-bar application
```

## Tests

```bash
.venv/bin/pytest tests/test_key_vendor_aliases.py tests/test_live*.py -v
```

## License

MIT
