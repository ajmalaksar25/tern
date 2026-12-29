# Local verification

Measured 30 December 2026 on the owner's Apple silicon Mac running macOS 27.3. Results are local observations rather than performance guarantees.

## Shipping footprint

- 4,264,768 bytes for the executable. The installed bundle uses 42.7 MiB on disk, including the English/Russian/Ukrainian INT4 weights and Silero VAD.
- The ZIP is 37,262,657 bytes (35.5 MiB). For context the upstream [Freefall 0.4.0 release](https://github.com/walidboulanouar/freefall/releases/tag/v0.4.0) lists a 149,816,479-byte macOS DMG. The packaging and features differ. Freefall's [local speech options](https://github.com/walidboulanouar/freefall/blob/07f946267b24154658c5506bef07ae13e83a074e/README.md) download their weights separately.
- The installed menu-bar process measured 38.3 MiB resident after launch and 0.0% CPU at an idle sample. After opening the panel and submitting Stop, RSS was 82 MiB and macOS reported 29.9 MiB physical footprint via vmmap. RSS includes shared mappings. Neither value includes separate Apple Intelligence service processes.

## Performance

Medians from three fresh processes on the same machine. Commands used were `/usr/bin/time -l build/slip bench`, `PYTHONPATH=.deps/freefall/src PYTHONDONTWRITEBYTECODE=1 /usr/bin/time -l python3 tests/baseline.py` and `/usr/bin/time -l build/slip dry-run --audio build/command.aiff`.

| Test | Median time | Median process peak RSS |
| --- | ---: | ---: |
| 80,000 instant commands through the Blood bridge | 33.9 ms | 23.5 MiB |
| Same 80,000 requests to Freefall's Python instant matcher | 257.0 ms | 24.0 MiB |
| TinyASR cold process, 1.39 seconds of synthetic speech through dry-run | 150 ms | 87.4 MiB |

The router timings cover the in-process loops, excluding startup. Each repeats the same eight commands 10,000 times. All 80,000 matched on both sides. The Swift host calls Blood and returns command lines. The upstream matcher returns Python intent objects. The measured 7.6× difference applies only to these routes. Neither benchmark times desktop events, remote planning, or a full Freefall session. The audio time includes process startup, model loading, decoding and plan validation. No comparative whole-app CPU or memory result was established.

## Functional evidence

- Blood check, all six unit tests and lint passed. Signature verification passed for the built and installed app. The installed bundle matched the build byte for byte. ZIP integrity passed.
- All 11 synthetic English utterances produced the expected actions, including Click, Copy, Paste, New tab, Undo, Double click, Command L and Open TextEdit. These are regression cases from one installed system voice. They do not measure real-world speech accuracy.
- Freefall's native FixtureApp accepted accessibility insertion of “invoice” and an accessibility Search press. The observed window showed results. A spoken “Click invoice result two” selected control 4 and the label changed to “Opened invoice result 2”. The drawing controller accepted a circle at control 5. The local model selected control 5 and stopped when “Opened invoice result 3” appeared. A separate window-description request correctly returned all three labels without executing actions.
- The installed app opened its text panel, accepted text via accessibility and dismissed the panel on Return. Pointer movement, right and double clicks, drag, scroll, key chords, held keys, text, points, circles, arrows and clear passed native dry-run event planning. An invalid coordinate and mutation in Guide were rejected.
- Live microphone capture, physical global shortcuts, real user takeover during an action, visual alignment of annotations, long-running autonomous work and coverage across other apps and displays remain unverified. No account, browser session or external messaging workflow was used as a test target.
