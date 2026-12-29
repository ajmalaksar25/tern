# Slipstream

A menu-bar computer-use agent for Apple silicon. Speak or type to control Mac apps, inspect controls, highlight a target or ask about a window. The app runs locally, with no API keys, server, Python runtime or paid inference. The speech model and voice commands are configured for English.

## Start

Open Slipstream.app. Find the waveform in the menu bar. If the icon is hidden, open the running app again to show the command panel.

- Hold **Control + Option + Space** while speaking. Release to run the command.
- Press **Control + Option + Return** for the text panel. Return submits the command. The panel title shows the mode.
- The default mode is **Control Mac**, which performs real actions. Choose **Preview actions** to inspect a plan, **Guide** to point and explain, or **Background** to use accessibility and process-targeted input. See **Show last result** for output and errors.
- During a menu-bar task, use Escape, move the mouse or type to interrupt. The menu also has **Stop and clear drawings**. Interruptions cancel pending steps. An OS event already sent cannot be recalled. CLI jobs do not install the menu-bar input monitor.

Use **Permissions…** in the menu for Accessibility (input and controls), Microphone (push-to-talk), Input Monitoring (takeover) and Screen Recording (window vision and OCR). Reopen the app after changing grants. The app is locally ad-hoc signed. Permissions granted to a development terminal may differ from permissions granted to the app. It does not install a login item.

## Commands to try

| Say or type | What happens |
| --- | --- |
| Open Calculator | Launch or activate the app |
| Open TextEdit then press Command N then type Hello there | Run a sequence and type the final text |
| Select all, then copy | Run two shortcuts |
| Scroll down | Scroll at the pointer |
| Click the Search button | Resolve an accessible name and recheck it before pressing |
| List controls | Show numbered controls in the result |
| Focus #1 | Focus a numbered field |
| Circle Archive | Draw over the named control |
| Look at this window and describe the chart | Answer about the chosen window, without posting input |
| Select the third invoice result. Done when the label says Opened invoice result 3. | Ask the local model for steps and check the visible result |
| Again | Repeat the last successful menu-bar request |

After **type** or **dictate**, the remaining text is literal, including words like “and press Return”. Speak the next command separately. Use explicit Freefall lines for sequences with an action after typed text. Recognition may add punctuation.

## Terminal

From this directory, use the development launcher below. The installed executable is also at `~/Applications/Slipstream.app/Contents/MacOS/Slipstream`. Use a quoted path when needed.

```sh
build/slip doctor
build/slip route 'Open Safari then press Command L'
build/slip dry-run 'Open TextEdit then press Command N then type Hello'
build/slip transcribe recording.aiff
build/slip dry-run --audio recording.aiff
build/slip dry-run --planner 'Launch the Calculator application'
build/slip background --app TextEdit 'list controls'
build/slip guide 'circle 400 300 45'
build/slip dry-run --lines $'move 120 180\nclick 120 180 right\ndrag 120 180 420 320\npress cmd+z'
```

Replace `dry-run` with `drive` for real foreground input. Use `background --app NAME` to target one running app. `--planner` forces the local model, even for a shortcut. A planner preview shows its next action only, since the screen has not yet changed. Use `--lines` for the native command grammar. Coordinates are logical points from the top left of the display containing the pointer when the task starts. Element IDs belong to the current screen and can change after an action.

The native executor covers moving, single, double and right clicks, dragging, scrolling, typing, chords, key and mouse holds and releases, waits, app and URL opening, and accessibility presses, focus and insertion. Guide supports pointing, circles, arrows, boxes, ink, cards and clearing. Use `inspect X Y W H` for OCR and `copy X Y W H` for an explicit clipboard image. Region commands read visible display coordinates, including other windows in that rectangle. Window questions beginning with “look at” or “describe this window” use a window-only image when supported and accessible labels otherwise.

## Design and limits

[OpenAI's public Skydive description](https://openai.com/index/meet-skydive/) sets the interaction goal. Its proprietary implementation was unavailable. This project reuses the actual [Freefall Mac sources](https://github.com/walidboulanouar/freefall/tree/07f946267b24154658c5506bef07ae13e83a074e/app/Sources). The build compiles FreefallCore and FreefallClient with size optimization and strips unused code. The Python service, network protocol, credentials UI and continuous media streams are absent.

1. [Blood](https://github.com/anomalyco/blood) compiles the decision engine to a static library. It decomposes utterances, compiles shortcuts, resolves labels, checks explicit completion text and supplies planner instructions. The Mac host calls the exported functions in process.
2. [Telegram TinyASR](https://huggingface.co/TelegramMessenger/TinyASR) handles speech via its [upstream C ABI](https://github.com/dkaraush/tinyasr/tree/c2e03f26442ab2e4b9e14c3919a85eede2f86d84). Cargo builds this upstream library only. Audio is converted to 16 kHz mono floats and fed in chunks. Model loading overlaps microphone startup. The decoder uses one thread and greedy decoding. If a recording of up to one second yields nothing, the app retries with leading silence, then with a wider beam. Long recordings still use TinyASR's streaming file decoder. The speech model is released after the utterance.
3. Swift bridges AppKit, audio, Apple Foundation Models, Accessibility, Vision, ScreenCaptureKit and the native Freefall action executor. No frames are captured while idle. A direct shortcut needs neither a screenshot nor a language model. Named actions prefer the accessibility tree. A missing foreground label can fall back to unique OCR text.
4. Open-ended goals use Apple's on-device model when available. The agent enumerates actual control IDs, constrains the next choice with a schema and observes the app after execution. Commands use Freefall's native execution checks. This build omits Freefall's separate Python safety and confirmation system. Inspect proposed actions before using it on important data. Screen text can mislead the model.

This is a working local variant, with narrower coverage than Skydive or full Freefall. It takes turns on key release. It has no simultaneous conversation while speaking, continuous screen video, durable task memory, arbitrary model providers or cross-platform clients. A follow-up replaces the current turn. The model can choose a wrong action or report success too early. Its available actions are a subset of the explicit command grammar. Complex visual tasks still need explicit coordinates or controls. Background support varies by app, especially for canvases, hidden windows and custom controls. AppKit menu-bar behavior and permissions can vary by installation. See [verification](docs/VERIFICATION.md).

## Build and test

Use an Apple silicon Mac, macOS 26 or newer, the macOS 27 SDK with Swift 6.4, Git, curl and a recent Cargo toolchain supporting edition 2024. The visual model path needs macOS 27 and a vision-capable Apple Intelligence model. The first build fetches Blood 0.0.26, two pinned source trees and verified model files. The installed app needs none of the build tools.

```sh
./setup.sh
./build.sh
tests/check.sh
tests/speech.sh
WITH_MODEL=1 tests/fixture.sh
```

The fixture test opens a temporary Mac window and acts only on that named fixture. Omit WITH_MODEL for the deterministic path. Python 3.11+ is used only by the upstream benchmark. The source and dependency checkouts remain separate from the signed bundle. Freefall's MIT notice and the corresponding Blood and TinyASR licenses ship in the app.
