# Verification

Start with the [Skydive and HeyClicky task benchmark](BENCHMARK.md). Run `python3 tests/parity.py` after building. The checks below isolate individual components and costs.

## Tern 0.5.5

2 January 2027, M4 Pro, macOS 27.3. This version came from a live session in which most requests went wrong.

**A whole session, by voice.** `bash tests/session.sh` has a Mac voice read those requests into hands-free mode in place of the microphone, in Preview. The cases are in `tests/sessions/hands-free.tsv`, with other names in place of the real ones.

| Voice | Right | What went wrong |
| --- | ---: | --- |
| Samantha | 9/10 | One letter heard twice in a spelled name |
| Daniel | 7/10 | The made-up site name and the spelled name misheard |
| Rishi | 7/10 | “New tab” heard as “new time”, and the spelled name |

With the words as text, all ten are right. `bash tests/controller.sh` checks that.

**Noticing the end of speech.** Tern used to call anything below −50 dBFS a pause. It now asks Silero VAD v6.3, which was already in the app for the recognizer. Recorded sentences with real noise, 5 to 20 dB below the voice, 18 mixes for each noise:

| Noise | Loudness | Silero v6.3 | FireRedVAD |
| --- | ---: | ---: | ---: |
| Air conditioner | 0% | 100% | 100% |
| Vacuum cleaner | 0% | 100% | 100% |
| Typing | 39% | 100% | 100% |
| Many people talking | 22% | 100% | 94% |
| One person talking close by | 28% | 78% | 61% |

The numbers are how often a pause was noticed within 2 s. TEN VAD was left out because its licence forbids competing uses. `tests/duplex.sh`, end of speech to a finished turn:

| | Before | Now |
| --- | ---: | ---: |
| Quiet room, median | 0.27 s | 0.24 s |
| Quiet room, 90th percentile | 1.60 s | 0.28 s |
| Fan 10 to 20 dB below the voice | 0.56 s | 0.25–0.30 s |
| Someone talking next door, 20 dB below | 5.9 s | 3.0 s |
| Sentences with a pause, cut in two | 3/20 | 2/20 |

The detector costs 0.09 ms for each 32 ms of sound. Talk next door still gets into the request in most cases.

**Unchanged.** Planning scores are the same as in 0.5.3. All other suites pass.

Not checked: a real microphone or a real room, a real meeting, and the everyday tasks in real apps, which were last run with 0.5.3.

## Tern 0.5.4

1 January 2027, M4 Pro, macOS 27.3. Planning scores are the same as in 0.5.3.

**Permissions.** macOS 27.3 can limit an app to some apps and ask about each of the others. Checked on a Mac where Tern was limited to 90 apps:

| Situation | Result |
| --- | --- |
| Opening an app, looking around, previews | macOS asks nothing |
| Using an app that hasn’t been answered yet | One question, on screen after 0.6 s and in front of every window |
| Using an app that was turned down before | macOS doesn’t ask again. Tern says it isn’t allowed after 3 s |
| The pointer and **Esc** while a task runs | Both stop it, also with only some apps allowed |

`bash tests/interruption.sh` covers waiting for the answer, a no, no question at all and stopping meanwhile. It also checks that a leftover tooltip under the menu bar isn’t taken for an open menu, which sent commands to the wrong app.

**Smaller planning models.** None under 400 MB comes close to Apple’s built-in one, on the same 103 plans as below:

| Model | File | Correct | Median |
| --- | ---: | ---: | ---: |
| Apple, built in | – | 87 | 1.33 s |
| Qwen3.5-0.8B, 3-bit | 398 MB | 33 | 0.25 s |
| Bonsai-1.7B, 1-bit | 248 MB | 31 | 0.24 s |
| LFM2.5-350M, 8-bit | 379 MB | 29 | 0.23 s |
| Needle 3 | 35 MB | 21 | 0.91 s |
| LFM2.5-230M, 8-bit | 247 MB | 13 | 0.10 s |
| FunctionGemma 270M | 292 MB | 11 | 0.59 s |

They mostly press the wrong control when the words differ from its name. None was fine-tuned.

Not checked: answering macOS’s question, and the steps in System Settings from start to finish.

## Tern 0.5.3

31 December 2026, M4 Pro, macOS 27.3.

| Measurement | Result |
| --- | ---: |
| App on disk, including models | 61 MiB |
| Compressed app | 51.8 MiB |
| Idle physical footprint, floating controls visible | 31 MiB |
| Highest peak seen while planning | 122 MiB |
| Idle CPU | 0% |
| “Open” an installed app or an address, planned | 0.1 s |

**Planning from the screen.** `bash tests/scenes.sh <set>` gives the planner made-up and real app screens and checks the plan. Nothing is clicked. Median time is about 1.4 s.

| Set | Correct | |
| --- | ---: | --- |
| dev | 23/27 | Used for tuning |
| held | 19/24 | Measured often, never tuned for |
| seen | 13/15 | “This”, “that link” |
| unseen | 10/11 | |
| fresh | 22/26 | **18/26 on its first run**, before its failures were fixed. The first run is the fairer number |

**Real actions.** `WITH_MODEL=1 bash tests/actions.sh` clicks through a made-up app: asks before sending and deleting, does nothing after a no, chooses menu commands, answers the dialog behind “leave the meeting”, switches windows, finds a control that hides until the pointer moves, and reports a frozen app instead of waiting.

**Everyday tasks.** `python3 tests/everyday.py` uses the real apps and reads the result back without Tern. It needs an idle Mac. See the [benchmark](BENCHMARK.md) for results.

**Live voice.** `bash tests/duplex.sh`, synthetic audio only: end of speech to a finished turn takes 0.27 s at the median and 1.60 s at the 90th percentile. A lone “Stop” was caught 3 times in 5. Tern obeyed its own voice once in 15 trials.

Not checked: a real microphone or room echo, a real meeting, saving a reminder, brightness, and answering a confirmation by voice.

## Tern 0.4.5

`WITH_MODEL=1 bash tests/controller.sh` checks a conversational follow-up after opening a browser, personal name corrections and an explicitly spelled address in Preview. `bash tests/interruption.sh` checks cancellation and target changes. `bash tests/verify-outcomes.sh` checks the compiled Blood matcher.

A separate eight-question experiment with [TinyDecide](https://huggingface.co/TheREZOR/TinyDecide) got three choices right, including two browser selections. It picked Camera when given the blocked microphone control among five options. This was a small English zero-shot trial, with no calibration. Tern does not bundle the model.

## Tern 0.4.1

Run `WITH_MODEL=1 bash tests/controller.sh` to replay final transcripts in Preview with isolated settings. The Comet cases require Comet to be installed. `bash tests/outcomes.sh --planner` checks a real control lookup against a disposable Mac window. `bash tests/interruption.sh` checks cancellation and duplicate actions with an injected decision.

## Tern 0.4

After building, run the following on a Mac. The last test opens a temporary app. It needs Accessibility. Add `--capture` for isolated screenshots and `--planner` for a numbered lesson using Apple Intelligence.

```sh
bash tests/controller.sh
bash tests/interruption.sh
bash tests/outcomes.sh
```

The controller uses preview mode and injected final transcripts. The fixture checks actual drawing geometry, unchanged app state during guidance, and which result opened after each follow-up. Browser recovery uses previews and simulated input. Live websites, microphone accuracy and arbitrary desktop tasks remain unverified.

## Tern 0.3

Measured on Apple silicon, macOS 27.3. See the [voice study](STUDY.md) for recognition and task completion.

| Measurement | Result |
| --- | ---: |
| App on disk, including models | 44.2 MiB |
| Compressed app | 36.8 MiB |
| Idle physical footprint, floating controls visible | 18.2 MiB |
| Idle RSS | 48.5 MiB |
| Blood, 80,000 direct routes | 38.0 ms |
| Freefall Python matcher, same requests | 258.6 ms |

Idle memory is one post-launch sample before opening Home. The router benchmark repeats eight commands 10,000 times. It excludes process startup, speech, planning and desktop actions.

The installed bundle matched the build. Signature and ZIP checks passed. Accessibility checks opened Home, History, Workflows, Settings and the text panel. Stop interrupted a five-second wait and History showed Stopped. The fixture tests verified both direct and model-driven actions. Hardware shortcuts and microphone capture remain untested.

Run after building with Python 3.11+ available. The last two scripts open a disposable Mac window and use Accessibility. The planner test requires Apple Intelligence.

```sh
tests/check.sh
tests/interface.sh
tests/interruption.sh
tests/speech.sh
tests/replay.sh --accurate
tests/replay.sh --continuous --accurate
tests/voice-session.sh
WITH_MODEL=1 tests/fixture.sh
```

## Earlier build · Slipstream 0.2

Measured on 30 December 2026 on this Apple silicon Mac running macOS 27.3. These are local observations. Freefall source and test assets came from revision `07f946267b24154658c5506bef07ae13e83a074e`.

### Local Wispr Flow replay

The test selected the 100 newest matching recordings by row ID with English language detection, 16 kHz mono PCM16 WAV audio and nonempty raw ASR references. Total audio was 941.62 seconds, containing 2,916 reference words. This is a convenience sample from one speaker. The recognizers share no ground truth. Wispr can also make mistakes.

The read-only query retrieved only audio and raw speech recognition text. An isolated Swift test executable accepted PCM on a pipe and ran the same converter and streaming TinyASR code as the app. The executable did not link desktop execution, history, the language model or the Blood router. Neither the microphone nor desktop actions were used for this replay. No recordings or transcripts were exported or committed.

| Decoding | Word edits | Word disagreement | Exact clips | Empty | Decoder time |
| --- | ---: | ---: | ---: | ---: | ---: |
| Hold to talk, greedy | 312 | 10.70% | 30 | 0 | 94.49 s |
| Hold to talk, beam 4 | 282 | 9.67% | 41 | 0 | 98.27 s |
| Live mode, beam 4 | 286 | 9.81% | 40 | 0 | 110.01 s |

The first two runs informed the choice of beam 4 as the default. They used the release-to-submit path, which finalizes each recording. For live mode the test appended 3.6 seconds of digital silence per clip and counted only turns produced before finalization. There were 124 turns for 100 recordings and no additional turns from the final flush. Word disagreement uses the sum of word-level Levenshtein distances divided by total reference words after case folding, removing apostrophes and splitting into word tokens. Live scoring joins a clip’s turns, so the score does not penalize misplaced boundaries. It does not measure command success. Use hold-to-talk for uninterrupted dictation.

Decoder times cover conversion and speech processing in an accelerated replay, including added silence where applicable. They exclude loading the shared model, database access, scoring, audio capture, the GUI and planning. Live replay took 0.117 seconds per second of original audio. The full 100-clip live test peaked at 460.4 MiB RSS as reported by `/usr/bin/time -l` on the Python runner with its Swift child. Long dictation can use substantially more memory than quick commands.

A five-minute digital silence test ran in 0.103 seconds of decoding with 82.3 MiB process peak RSS. Before suppressing prolonged silent buffers the same test took 3.118 seconds and peaked at 105.8 MiB. Appending a spoken command to the silence yielded exactly one turn before finalization. These numbers exclude microphone hardware and GUI updates. Real room noise can keep the encoder active.

### App and command costs

- The executable is 4,558,080 bytes. The installed bundle uses 43.0 MiB on disk, including the INT4 speech weights and Silero VAD. The ZIP is 37,401,538 bytes (35.7 MiB). For context, the [Freefall 0.4.0 release](https://github.com/walidboulanouar/freefall/releases/tag/v0.4.0) listed a 149,816,479-byte macOS DMG. The features and packaging differ. Freefall's [local speech weights](https://github.com/walidboulanouar/freefall/blob/07f946267b24154658c5506bef07ae13e83a074e/README.md) are separate.
- The running app with the idle pill measured 46.4 MiB RSS, 18.5 MiB physical footprint in vmmap, and 0.0% CPU at one idle sample. After exercising the library and interrupting a task, physical footprint measured 50.1 MiB. These measures exclude Apple Intelligence services.
- The final routing check processed 80,000 requests in 37.8 ms through Blood and 256.7 ms in Freefall's Python instant matcher. Both matched all repeated commands. This comparison is limited to eight direct requests repeated 10,000 times, excluding process launch, speech and desktop work.
- The upstream [pause.wav](https://github.com/walidboulanouar/freefall/blob/07f946267b24154658c5506bef07ae13e83a074e/tests/fixtures/voice-bench/pause.wav) drove a real Freefall FixtureApp search in three cold CLI runs. Speech decoding, Blood routing, accessible field insertion and a Search press took 0.52, 0.49 and 0.48 seconds wall time. Median process peak RSS was 92.8 MiB. A separate process verified the results after every run. These times include CLI launch and greedy file decoding. They exclude fixture startup and the separate verification process.
- Freefall’s own speed harness uses a simulated desktop, STT, planner and decision latencies. There is no equivalent full-session speedup claim.

### Functional checks

- Blood check, 10 tests and lint passed. Both installed and built bundles passed signature verification and compared byte for byte. ZIP integrity passed.
- All 11 generated utterances in the file decoder suite and all 11 in the streaming release suite routed correctly. Four spoken requests in one continuous stream with two-second gaps yielded four separate actions before finalization in both speed settings. The first request was “Open Calculator, then press Command N.” The English model sometimes heard “Command Al” for Command L, which the shortcut parser handles.
- The native library test exercised history opt-in, deletion, workflow persistence, case-insensitive lookup, invocation and shortcut persistence in an isolated preferences suite. It rendered History, Workflows, Settings and the idle and listening strips using synthetic text. The installed app's actual accessibility controls opened the library, switched sections, displayed settings, opened the command box and accepted a five-second wait. Stop interrupted the wait and History displayed Stopped. A relaunch cleared the test entry.
- A recording event sink verified cancellation of input, drag rollback and release of held buttons and keys. A dry-run workflow also tested repeated steps and cancellation. Dry-run checks covered pointer movement, single, double and right clicks, dragging, scrolling, typing, held keys, shortcuts, points, circles and arrows. Invalid coordinates and a mutation in Guide were rejected.
- A three-line background workflow filled the test app’s field, pressed Search and opened result one. A synthetic spoken command opened result two. Guide drew a circle at result three. The on-device planner opened result three, then completed a separate request to refresh and open result one. Both completion labels were checked from fresh accessibility observations. The window description returned all three result labels.
- The physical microphone, audio device switching, physical hotkeys, cursor alignment across displays, interruption during real hardware input and long-running work in other applications remain unverified. Live mode has turn boundaries and one previous exchange for context. It can split long requests or mishear speech. The test suite does not establish full Skydive or Freefall parity.
