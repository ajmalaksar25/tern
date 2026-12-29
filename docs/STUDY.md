# How reliably does Tern follow spoken commands?

**Pilot study · 30 December 2026 · Apple silicon, macOS 27.3**

On five synthetic voices, Tern 0.3 recovered 93 of 120 live commands and 91 of 120 hold-to-talk commands. The biggest weakness was literal text. Both modes matched only 5 of 20 payloads exactly.

## 1. Command recognition

We wrote 24 commands with expected plans and six noncommands. macOS synthesized every phrase with Samantha, Daniel, Karen, Moira and Rishi. We also passed the 30 written phrases directly to the Blood router as a control.

| Input | Exact plans | Wrong | Missed | False activations | Precision | Recall |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Text | 24 | 0 | 0 | 1/6 | 96.0% | 100% |
| Hold | 91 | 15 | 14 | 5/30 | 82.0% | 75.8% |
| Live, baseline | 82 | 14 | 24 | 5/30 | 81.2% | 68.3% |
| Live, Tern 0.3 | 93 | 16 | 11 | 5/30 | 81.6% | 77.5% |

A match requires one complete plan in order. App and control names ignore case. Dictated and searched text must match literally. Precision divides matches by trials that produced a plan. Recall divides matches by all intended commands. A wrong plan lowers both. These metrics cover direct routing only. We did not execute these plans or invoke a fallback planner.

| Exact plan by task | Hold | Live, baseline | Live, Tern 0.3 |
| --- | ---: | ---: | ---: |
| Shortcuts | 31/40 | 20/40 | 31/40 |
| Named targets and scrolling | 36/40 | 37/40 | 38/40 |
| Two-step commands | 19/20 | 20/20 | 19/20 |
| Literal text and find | 5/20 | 5/20 | 5/20 |

The baseline missed “Copy” and “Paste” for every voice in live mode. We primed each new live decoder with 320 ms of digital silence. This recovered 13 plans, including all five “Copy” trials. Two previously correct plans regressed when “Command L” became “command owl” and “Command N” became “command in.” We tuned and retested on the same 300 trials. The effect needs independent validation.

Normalized word errors fell from 37 to 26 per 515 words in live mode (7.18% to 5.05%). Hold stayed at 33 (6.41%). Word error alone misses changes to capitalization and punctuation.

All false activations came from “Open source software is useful.” Even the written control produced a launch plan. We did not attempt to launch an app. Five repetitions of one sentence cannot estimate the risk during ordinary conversation.

## 2. Observed task completion

For each voice and mode, a fresh [Freefall fixture](https://github.com/walidboulanouar/freefall/tree/07f946267b24154658c5506bef07ae13e83a074e/app/Sources/FixtureApp) received three tasks in order. Search for invoice, open result two, then press Search to reset the selection. Each trial checked its starting label, required the expected plan and checked the resulting label from a separate process. The harness can restore prerequisites outside the timed trial.

| Tern 0.3 | Verified | Median time |
| --- | ---: | ---: |
| Hold | 15/15 | 375 ms |
| Live | 15/15 | 491 ms |

Time includes accelerated decoding with a loaded model, routing, background execution and verification. It excludes speaking and fixture startup. These three tasks exercise accessible controls in one app. They cannot establish general desktop reliability.

## 3. Recorded speech

Before tuning, a separate speech-only executable replayed 120 local English recordings from one speaker (2,401.17 seconds, 5,896 reference words). It had no action executor. Only aggregate results are reported.

| Mode | Edits vs. Wispr Flow | Disagreement | 95% clip bootstrap | Exact clips | Decode time |
| --- | ---: | ---: | ---: | ---: | ---: |
| Hold | 864 | 14.65% | 11.47–17.59% | 28/120 | 237.6 s |
| Live | 878 | 14.89% | 11.72–17.87% | 27/120 | 262.4 s |

Wispr’s raw ASR output is a second machine transcript. The disagreement rate cannot tell which recognizer was right. Both modes returned one empty clip. Live mode split 30 clips into multiple turns. Joining turns for scoring hides those boundary errors.

We skipped the newest 200 matching rows to separate this sample from [earlier tuning](VERIFICATION.md). Database changes could cause overlap. We retained no identifiers. We case-folded text, removed apostrophes, tokenized words, then divided total word-level edit distance by reference words. We resampled clips 5,000 times with replacement (seed 2601) and took percentile intervals. They describe clip variation within this sample only.

## Reproduce

The baseline used [c628b42](https://github.com/ajmalaksar25/tern/tree/c628b42), TinyASR beam 4 and mono 16 kHz PCM in 80 ms chunks. Live replay appended 3.6 seconds of silence and scored only turns emitted before closing the stream. The second run used [b5dab10](https://github.com/ajmalaksar25/tern/tree/b5dab10). No physical microphone was tested.

```sh
python3 tests/summarize.py docs/study       # baseline
python3 tests/summarize.py docs/study/tern  # Tern 0.3
./build.sh
tests/replay.sh --accurate            # builds the replay executable
python3 tests/study.py                # five installed voices
python3 tests/tasks.py                # opens a test app, requires Accessibility
python3 tests/summarize.py
```

[Baseline data](study) · [Tern commands](study/tern/commands.csv) · [Tern fixture trials](study/tern/tasks.csv) · [Replay code](../tests/replay.py)

Optional private replay uses `tests/replay.sh --wispr 120 --offset 200 --accurate`. Add `--continuous` for live mode. It reads the local Wispr Flow database in read-only mode. No audio or personal transcripts are published.
