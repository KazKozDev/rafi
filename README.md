# Rafi

A desktop agent that hears you, sees the screen and works the computer with the mouse and keyboard. Choose an engine in Settings > Intelligence.

| Model | Runs | Needs |
|---|---|---|
| Qwen Omni (default) | Alibaba Cloud | a DashScope key |
| Gemini Live | Google | a Gemini key |
| Gemma 4 | this computer, through [Ollama](https://ollama.com) | `ollama pull gemma4:e4b`, about 10 GB of free memory |

With Gemma 4 the screen and your voice stay on this computer. It makes more mistakes than the other two and answers in writing.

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
make doctor

# Offline speed tests (no model, no network, no real input)
make bench-speed
```

## Live speech and screen

- **Live** streams the microphone and screen frames to the model you picked. Typed and spoken requests share a conversation. Instant commands ("scroll down") use no model.
- **Live opens when you need it.** While it is closed the Mac app listens for the name "Rafi" on this Mac (Apple's on-device recognition; Settings > Voice). The name, a typed request or the microphone button opens Live, and the words said while it connects are sent too. A few seconds after a spoken request is done Live closes by itself. A typed request opens it without the microphone and closes it as soon as it is answered; then nothing is sent until you type again or say the name.
- With Qwen Omni, common Russian and English commands go straight to DeepSeek on DashScope. Live handles conversation and explicit screen annotations and can delegate other requests. The planner uses app controls for edits. DeepSeek receives a fresh screenshot and the command outcome for its next decision. A separate Qwen vision call checks uncertain text edits and the final result against your request. Missing evidence stops the task. This adds latency and billable calls. The safety gate still runs independently.
- For labelled controls on macOS, the Qwen planner can use `point "Create"` to click the center of a unique text match. Apple Vision reads the captured frame locally. An ambiguous label needs another approach.
- Run `make bench-planner` to replay regressions for UI interaction and web lookup. The offline benchmark scripts the planner, client acknowledgements and visual scores. It tests control flow without measuring model accuracy or touching the desktop.
- **Rafi does not listen while it works or speaks.** With Qwen Omni the microphone is silent from its first action or word until the request is done, so it cannot interrupt itself. Click the orb or press Esc twice to stop it. Replies are spoken if Settings > Voice > Speak replies aloud is on; with Qwen Omni you pick a female or male voice there.
- For a while after a spoken request (2 minutes, or what Settings > Voice says; it can be off) you can go on without the name: the text of what you say goes to the planner's model, which answers whether it is meant for Rafi. If it is, Live opens again and knows what was done before. Esc twice or Stop ends this.
- Settings check a new key with its company before saving it. If the company cannot be reached, press Enter again to save the key anyway.
- Rafi moves the real mouse, clicks and types in any app, like a person. Touch the mouse while it is acting, or press Esc twice, and it stops. The first look in the setup only rehearses: it shows the step and touches nothing.
- Live timing in the HUD measures from the client's receipt of speech activity to the first successful input posting, excluding rehearsals. Provider activity can arrive later than actual speech onset. The FixtureApp benchmark measures from the audio waveform to acknowledgement, so the two readings use different endpoints.

## Config

Edit `~/.config/rafi/config.toml`:
- `provider`: `dashscope:qwen3.8-omni-flash` | `gemini:gemini-3.5-flash-lite` | `ollama:gemma4`
- `live_provider`: `qwen:qwen3.8-omni-flash-realtime` | `gemini-live:gemini-live-1` | `ollama:gemma4`
- `decider`: `local` (offline zero-latency safety gate)
- `stt_language`: the language you speak, as an ISO 639-1 code (e.g. `ru`, `en`)

## Safety

Rafi asks before it sends a message, deletes, pays or enters credentials (Settings > Behavior). Esc twice stops everything. What it sees, sends and stores, and where your keys are kept: [SECURITY.md](SECURITY.md).

## Project Structure

```
src/rafi/
├── act/        # Native OS mouse, keyboard, and Accessibility execution
├── audio/      # Microphone and WAV input, VAD, stop words
├── brain/      # Streaming line-by-line planner loop
├── capture/    # Continuous ScreenCaptureKit frame ring buffer
├── live/       # Full-duplex LiveAgent and its Live backends
├── providers/  # DashScope (Qwen), Gemini, Ollama (Gemma 4)
├── safety/     # Local deterministic safety gate and kill switch
└── server/     # Local WebSocket hub and session coordinator
app/            # Native Swift/SwiftUI macOS menu-bar application
```

## Tests

```bash
.venv/bin/pytest tests/test_key_vendor_aliases.py tests/test_live*.py -v
```

## License

Free for personal and other noncommercial use: [PolyForm Noncommercial 1.0.0](LICENSE). Commercial use needs a paid license: contact [KazKozDev](https://github.com/KazKozDev). Parts that come from earlier MIT-licensed work stay under MIT (see the end of the file).
