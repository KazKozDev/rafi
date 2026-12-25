# Rafi — AI voice agent for macOS that controls your desktop

**First we typed. Then we clicked. Now we ride.**

Your voice is the new interface. Tell Rafi what you want and watch your Mac go. It sees the screen and does the clicking and typing for you. Want the wheel back? Just touch the mouse.

This is vibe riding. Hop on.

![Rafi's painted steering wheel wakes with a ring while it listens, then turns after the pointer while it works](docs/images/wheel.gif)

macOS 14+ · Needs a DashScope key · Your screen goes to the model you pick · Beta

---

## Quick start

You need a [DashScope key](https://modelstudio.console.alibabacloud.com) from Alibaba Cloud, which bills you for use.

**Download:** get `Rafi.dmg` from [Releases](https://github.com/KazKozDev/rafi/releases) (Apple silicon) and drag Rafi to Applications.

The app has no Apple developer signature and is not notarized, so macOS puts it in quarantine and refuses to open it. Take it out once, in Terminal:

```bash
/usr/bin/xattr -dr com.apple.quarantine /Applications/Rafi.app
open /Applications/Rafi.app
```

Do this only for a copy from the Releases page; its checksum is in `SHA256SUMS` there. Without Terminal: try to open the app, then System Settings > Privacy & Security > Open Anyway.

**Or build it.** You need the Command Line Tools with Swift 6 (`xcode-select --install`) and Python 3.11+ or [uv](https://docs.astral.sh/uv/):

```bash
git clone https://github.com/KazKozDev/rafi.git
cd rafi
make app
open app/build/Rafi.app
```

The first run asks for the key and for three permissions: Screen Recording, Accessibility and Microphone. After that Rafi lives in the menu bar: click its icon to bring up the steering wheel, right-click for Settings.

## Talk to the wheel

- **Ring around the wheel:** you are heard, and your voice and screen are going to the model. Just say what you want: "open Calculator".
- **No ring:** click the wheel once and the ring appears. Or start with the wake word: "Rafi, open Calculator".
- **The wheel is turning:** Rafi is at work and does not listen until it is done.
- **Stop:** click the wheel again, or press Esc twice.
- **Type instead:** double-click the wheel.

For two minutes after a spoken request you can go on without the wake word. Answers come in writing; to hear them, turn on Settings > Voice > Speak responses aloud.

## Control Mac apps by voice

Some things to start with:

| Say or type | Rafi does |
|---|---|
| "open Calculator" | Opens the app |
| "scroll down" | Scrolls under the pointer |
| "next tab" | Presses Control-Tab |
| "zoom in" | Presses Command-Plus |
| "type hello" | Types it where the cursor is |

Typed, these short commands run at once, without a model. Everything you say, and anything longer, goes to the model: it looks at the screen, acts, and looks again.

## What it can do without asking

- **It works on its own**, but asks before it sends a message, deletes, pays or enters credentials. With Settings > Behavior > Autonomy on Autonomous, only deleting still asks.
- **It stops** when you touch the mouse or keyboard (Stop on touch, on by default) or press Esc twice.
- **Quitting an app can lose unsaved work.** Rafi asks before it quits one, unless it is on Autonomous. If the app has not closed after 1.5 seconds, Rafi forces it to.

## What leaves your Mac

- **While the ring is on**, the whole screen and your voice go to the model you picked. A typed request sends the screen and the text. Hold the pointer over the menu bar icon to see what is sent and to whom.
- **Your last requests and stated preferences** go to the model too, to help with the next one. Settings > Privacy > Remember recent tasks turns this off.
- **While it waits for the wake word**, sound stays on this Mac, in Apple's on-device recognition.
- **In the two minutes after a spoken request**, the text of what is said nearby goes to the model's company, to tell whether it is meant for Rafi. Settings > Voice > Continuous conversation turns this off.
- **Password fields** are blacked out before a frame is sent. In Chrome and other Chromium browsers this is best effort.
- **Your key** is kept as plain text in `~/.rafi/keys.json`, readable only by your account. There is no telemetry.

The full account is in [SECURITY.md](SECURITY.md).

## How it works

```text
voice or text → model + screen → safety gate → mouse and keyboard → new look at the screen → answer
```

A Swift app captures the screen, listens and moves the pointer. A Python process on the same Mac, the brain, talks to the model and checks every action against the safety gate before it runs. More in [docs/live.md](docs/live.md).

## Configuration

| Model | Runs on | Needs | State |
|---|---|---|---|
| Qwen Omni (default) | Alibaba Cloud | DashScope key | Tested |
| Gemini Live | Google | Gemini key | Not tested yet |
| Gemma 4 | This Mac, through [Ollama](https://ollama.com) | `ollama pull gemma4:e4b`, about 10 GB of free memory | Not offered in the app for now; slower, makes more mistakes, answers in writing |

Pick the model in Settings > Intelligence. Options for the config file are in [docs/configuration.md](docs/configuration.md).

## Limitations

- Beta: watch it while it works, and keep it away from anything you cannot undo.
- Built and run on Apple silicon. Intel Macs are untested.
- The wake word is heard only in languages for which macOS has an on-device speech model.
- Windows and Linux clients are in [clients/](clients/README.md) and are experimental.
- Free for personal and other noncommercial use; commercial use needs a paid license from [KazKozDev](https://github.com/KazKozDev). The code is source-available, not open source.

<details>
<summary>Development</summary>

### Rehearsal without a key

In the project folder this runs a fixed script: it plans every click and touches nothing.

```bash
make demo
```

```text
cmd 1.2  move 640 360
cmd 1.3  click 640 360
cmd 1.4  type "hello from Rafi"
  would post: unicode('hello from Rafi')
result: done after 1 turn(s), 5 command(s): dry run finished, nothing was sent to your apps
```

### Commands

```bash
make doctor       # permissions and keys, with fixes in plain words
make test         # Python and Swift tests
make bench-speed  # offline speed tests: no model, no network, no real input

# microphone input for the command line
uv pip install --python .venv/bin/python -e ".[dev,voice]"
```

### Layout

```text
src/rafi/     the brain: live/ models, brain/ planner, safety/ gate, act/ input, server/ local WebSocket
app/            the Mac app, Swift and SwiftUI
clients/        Windows and Linux clients, Rust
protocol/       the messages between the brain and its clients
```

</details>

---

<div align="center">

![macOS](https://img.shields.io/badge/macOS_14+-333?style=flat-square&logo=apple&logoColor=fff)
![Python](https://img.shields.io/badge/Python_3.11+-333?style=flat-square&logo=python&logoColor=fff)
![Swift](https://img.shields.io/badge/Swift_6-333?style=flat-square&logo=swift&logoColor=fff)
![License](https://img.shields.io/badge/PolyForm_Noncommercial-333?style=flat-square)

[Issues](https://github.com/KazKozDev/rafi/issues) · [CONTRIBUTING](CONTRIBUTING.md) · [SECURITY](SECURITY.md) · [LICENSE](LICENSE) · [CHANGELOG](CHANGELOG.md) · [Live](docs/live.md) · [Configuration](docs/configuration.md) · [LinkedIn](https://www.linkedin.com/in/kazkozdev/)

</div>
