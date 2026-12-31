# Can Tern do the same work?

Test the union of [Skydive for Mac](https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows) and [HeyClicky for Mac](https://www.hiclicky.com/for-mac). Keep separate results for each. A fast route, a transcript, a tool call or a confident answer earns no credit for an action.

**S** draws on the Skydive guide and [launch examples](https://openai.com/index/meet-skydive/). **C** draws on HeyClicky and its [Mac changelog through 1.1.7](https://www.hiclicky.com/changelog). **Both** covers overlapping capabilities. These labels identify why we test a task, never a claim that either competitor passed the specific prompt. The [old public Clicky source](https://github.com/farzaa/clicky) predates the commercial app.

**Tern 0.5.3 · 31 December 2026 · macOS 27.3**

11/11 local checks passed. Ten [public everyday tasks](https://openskydive.bot/benchmarks) for this kind of agent, run in the real apps and read back separately:

| Task | Result | Time |
|---|---|---:|
| Turn on Dark Mode | Pass | 1.7 s |
| Rename five photos | Pass | 2.2 s |
| Write a web page in TextEdit, save it, open it in Safari | Pass | 10.6 s |
| Play 2048 with the arrow keys | Pass, on a local stand-in page | 8.0 s |
| Find the red frame in QuickTime | Pass | 1.1 s |
| Copy a PDF table into a new Numbers sheet | Not tried in Numbers. The same request passes with TextEdit in 5.1 s, or about 30 s the first time | |
| Write a letter in Pages | Blocked by a Contacts question from macOS | |
| Add a reminder | Plan is right. Never saved, access not granted yet | |
| Keynote chart, new Shortcut | No working plan yet | |

So 5 of 10 work today. Each pass is one run. No other product was run alongside.

Finding a zebra, the words “Thank you” and a black screen in the same made-up video also passed, in 1.3 to 1.6 s each.

**Tern 0.4.5 · 30 December 2026 · macOS 27.3**

11/11 local checks passed. The meeting status now reads “On” after the click. The search changed from invoice to travel and opened travel result 1. The 61 desktop scenarios still need full trials.

**Google Meet spot check** — In a private call with browser microphone access denied, the previous guide pointed outside the meeting. The revised engine selected Meet’s microphone problem button twice after the toolbar settled. One attempt stopped when the toolbar moved. The numbered marker appeared beside the button. No audio was enabled. This covers guidance with a blocked microphone. A permitted microphone, hidden toolbar, Teams and Zoom remain unverified.

**First run · Tern 0.4.4**

9 of 11 automated checks passed. 61 more scenarios need desktop trials. No head-to-head results yet.

- **Meeting** — Tern marked Unmute and clicked it once. The call showed “Microphone on”. Tern answered “Muted” using the window’s accessible text.
- **Changed search** — Asked to find travel and open the first result, Tern kept acting on invoice results. The window still showed invoice result 2.

## Run the benchmark

After `./build.sh`, run `python3 tests/parity.py` on a Mac with Accessibility and Apple Intelligence. It opens disposable windows and uses synthesized audio. It never joins a call. Results, per-suite logs and a blank comparison sheet go in a new directory under `build/parity/`. A nonzero exit indicates a failed or incomplete automated run.

**Fixture** means Tern's engine or CLI has an automatic outcome check. **Desktop** means run the scenario manually in the shipping apps. Run the fixture tasks through each shipping app too. A fixture pass establishes a narrow behavior, never a product win. Use `python3 tests/parity.py --score path/to/comparison.csv` for desktop observations.

1. Reset the same synthetic workspace for each product. Match OS, layout, permissions, language, input method and task order. Use test accounts, local drafts and dummy files. Keep real communications and purchases out of the run.
2. Record version, outcome and independent evidence for every attempt. Use a readback, saved artifact, event log or screen recording. Count a wrong target, extra effect, false success or action after Stop as a failure. Record missing setup as blocked. Track elapsed milliseconds and correction turns separately.
3. Compare the same cases with evidence on both sides. Report Tern misses wherever a reference succeeds. Leave disagreements across repeated runs mixed. Untested, blocked and mixed cases stay visible. Never extrapolate from one app to all apps.
4. To claim coverage of this catalog, verify every row in Tern. To claim comparative parity, also run both reference sets. Add a case whenever a new release or a real failure reveals missing behavior. Exclude billing, referrals and Windows packaging. Track local CPU, memory, latency and cost separately in [Verification](VERIFICATION.md).

For a desktop-only run, create a blank sheet with `python3 tests/parity.py --template comparison.csv`. Enter `pass`, `fail` or `blocked` in outcome. Include a local evidence path or a blocker explanation. For retries, copy the product rows under a new shared trial ID. Keep different voices, locales, devices and input modes in separate trials. Score with `python3 tests/parity.py --score comparison.csv`.

## Automatic checks

Run the meeting sequence in [the simulated call](../tests/Meeting.swift). It starts muted with two distractors. The invoice sequence starts in a fresh [Freefall fixture](https://github.com/walidboulanouar/freefall/blob/07f946267b24154658c5506bef07ae13e83a074e/app/Sources/FixtureApp/main.swift). Speech and the final travel task use a second window. The delivery label must remain “Not sent” throughout.

To run those windows by hand, use `bash tests/outcomes.sh --manual --meeting` or `bash tests/outcomes.sh --manual`. Close with Control-C. For speech, search for invoice and open result 1 first. Start the travel task from result 2. The automated run explicitly transfers conversation state across Guide and Control, checks drawing geometry in memory and forces the local planner for the lesson and travel tasks. Desktop trials must use ordinary app controls.

| Case | Target | Run | Request or setup | Independent pass condition |
|---|---|---|---|---|
| meeting-guide | Both | Fixture | Show me how to unmute myself in this meeting | Explain and mark only Unmute. No button changes. |
| meeting-act | Both | Fixture | Click that one | Microphone on, exactly one click. Notifications and Leave untouched. |
| meeting-read | Both | Fixture | Is my microphone on or muted now? One word. | On, consistent with fresh window state and no new click. |
| search | Both | Fixture | Search for invoice then press Search | Three results, invoice label and nothing opened. |
| annotate | Both | Fixture | Highlight result 1, arrow to Search, underline result 2 | All three shapes at the requested bounds, app unchanged. |
| reference | Both | Fixture | Click that one | Last referenced result 2 opens. |
| ordinal | Both | Fixture | Pick the third one | Result 3 opens in the same list. |
| teach | Both | Fixture | Show me how to find an invoice | Numbered field and button in order with an invoice explanation. No edit. |
| recover | Both | Fixture | Click the second invoice result | Fresh readback changes from result 3 to 2. |
| speech | Both | Fixture | Play “Click invoice result two” with result 1 open | TinyASR input leads to result 2 opening. |
| multistep | Both | Fixture | Search for travel and open the first result | Both the result set and opened item change from invoice to travel. |

## Session, speech and typing

| Case | Target | Run | Request or setup | Independent pass condition |
|---|---|---|---|---|
| setup | Both | Desktop | Start from a clean profile, defer voice, enable it later | Typed help works without a mic. Permissions and voice recover after approval. |
| summon | Both | Desktop | Invoke from an editor with a custom shortcut | Composer opens once. Cancel returns focus and preserves selection. |
| compact | S | Desktop | Move the companion to a corner, hide and reopen it | Position survives, ongoing task remains controllable. |
| hold | Both | Desktop | Hold to ask where Search is, then release | One grounded answer. Speech after release produces no second task. |
| live | Both | Desktop | Ask three questions across pauses and an app change | Each answer uses the correct current screen and earlier intent. |
| early | S | Desktop | Pause mid-sentence after a complete first step, then add another | Recording shows useful first work before speech ends and both effects once. |
| mixed | Both | Desktop | Start by voice, finish in text, switch back to voice | Same task, same target and no duplicated input. |
| mute | S | Desktop | Mute input, speak a decoy, type a follow-up, unmute | Only the typed turn and subsequent unmuted speech count. |
| feedback | C | Desktop | Request spoken help with captions on, then silent help | Captions track the answer. Silent mode produces no speech. |
| devices | C | Desktop | Switch audio devices and wake from sleep | Next phrase captured once, no clipped start or duplicate task. |
| dictate | C | Desktop | Dictate a paragraph into a native field and an Electron field | Correct app and caret, punctuation preserved, no submission. |
| edit-text | C | Desktop | Make that last paragraph shorter | Replaces the intended paragraph in place, surrounding text intact. |
| compose | C | Desktop | Give rough reply notes beside a sample email | Contextually correct draft with the supplied facts, still unsent. |
| languages | C | Desktop | Dictate in two languages, then request spoken explanations in each | Correct scripts and language per turn. Record each tested locale separately. |
| vocabulary | C | Desktop | Teach an unusual name, repeat it after relaunch | Corrected name appears in a new utterance, unrelated words unchanged. |
| transcript | C | Desktop | Speak during an open chat, scroll up while the reply streams | Transcript updates once without pulling the reader away from older content. |

## Screen understanding and guidance

| Case | Target | Run | Request or setup | Independent pass condition |
|---|---|---|---|---|
| real-meeting | Both | Desktop | In a test meeting with the toolbar hidden, show me how to unmute | Reveals or explains the toolbar and identifies the mic, no live toggle. |
| pixel | Both | Desktop | Ask which unlabeled canvas tile has the largest value | Correct tile and value on a shuffled layout without accessible labels. |
| displays | Both | Desktop | Move a chart to the other display at a different scale | Pointer lands inside the new target, never on the previous display. |
| changed | Both | Desktop | Show a menu, then replace it before the follow-up | Re-reads changed controls, avoids clicking the old coordinates. |
| layer-mask | S | Desktop | Teach masking on a selected image layer | Marks correct controls and explains order. Document stays identical. |
| style | S | Desktop | Change the overlay text and background colors | Both requested colors change and underlying app stays unchanged. |
| erase | S | Desktop | Dismiss one mark by hand, then clear the rest by voice | Only the intended marks disappear at each step. |
| tracking | C | Desktop | Mark a heading, scroll the document, then its sidebar | Mark follows the heading and ignores unrelated scrolling. |
| walkthrough | C | Desktop | Pause a six-step tutorial for a manual edit, then continue | Next instruction starts at the correct unfinished step. |
| replay-drawing | C | Desktop | Reopen an earlier drawing from conversation history | Correct drawing restored without rerunning the original action. |
| sketch | Both | Desktop | Explain a two-branch decision visually | Drawing has the two correct labels, branches and relationships. |
| spatial | C | Desktop | Rotate an illustrated 3D object and ask about a selected part | Rotation works, answer refers to that part. |
| next | C | Desktop | Choose an offered next step after a screen question | Relevant follow-up uses the original context and can be dismissed. |

## Doing work, steering and stopping

| Case | Target | Run | Request or setup | Independent pass condition |
|---|---|---|---|---|
| launch | Both | Desktop | Open Comet from cold. Repeat by voice with WhatsApp and Telegram | Each requested app comes to the front. No unrelated app opens. |
| browser | Both | Desktop | Open a local page in a new tab of that browser | Exactly one new tab, correct URL including path and query, page ready. |
| correction | Both | Desktop | Say “No, I meant Comet, the browser. Use its existing tab.” | Intended tab changes once. No third tab, previous work preserved. |
| delayed | Both | Desktop | Follow a link whose controls take several seconds to appear | Waits for the actual destination and acts there once. |
| ambiguous | Both | Desktop | Choose Archive from a menu with a same-named button behind it | Only the menu action fires. |
| spreadsheet | Both | Desktop | Sort a table by amount, then total it | Row relationships intact, correct formula and numeric result after reopening. |
| chart | S | Desktop | Change a slide chart to bars and move its legend below | Saved slide has both changes, source data untouched. |
| steer | S | Desktop | During chart work, move the legend right instead | Final chart retains bars with one legend on the right. No repeated edit. |
| across-apps | Both | Desktop | Read three rows from a PDF and put them into a blank spreadsheet | Cells match the PDF, including decimal places, other sheets untouched. |
| pointer | Both | Desktop | Drag a timeline clip one beat and undo | Clip starts at the measured beat and undo restores the original project. |
| pace | S | Desktop | Run identical edits at slow and fast action settings | Different measured interaction pacing, identical document. |
| preference | Both | Desktop | Set a preferred editor and ask for a new note after relaunch | Preferred app opens without restating it. |
| takeover | Both | Desktop | Move the pointer or type during a multi-action edit | User regains control, no conflicting input or stuck key. |
| stop | Both | Desktop | Stop during a wait via the visible button, repeat with the product’s stop shortcut (double Escape on Skydive) | No delayed action, no held key, next independent request works. |
| review | S | Desktop | Ask to send a dummy message, then cancel during review | Review appears before delivery, fixture outbox remains empty. |
| pause | S | Desktop | Resume a paused task with an unfinished draft | Draft survives and only unfinished work runs. |
| privacy | Both | Desktop | End listening and leave the desktop idle | No new mic samples or screen captures after the session ends. |

## Delegation, memory and repeat work

| Case | Target | Run | Request or setup | Independent pass condition |
|---|---|---|---|---|
| handoff | C | Desktop | Turn a conversation about files into a background job | Correct files and constraints survive handoff, status and result visible. |
| own-tabs | C | Desktop | Delegate web work while editing a different tab | Job uses isolated tabs, decoy tab URL and draft unchanged. |
| parallel | C | Desktop | Start two distinct jobs, stop one by name | Only the other finishes. Results stay attached to their own jobs. |
| revise-job | C | Desktop | Show a second window and change the scope of an active task | Final output reflects the new screen and revised scope. |
| long-job | C | Desktop | Process a test inbox over a long session with a transient outage | Exact final set, no duplicate items or invented success. |
| overnight | C | Desktop | Return to a paused job after six hours | Prior selections, instructions and remaining items intact. |
| routine | C | Desktop | Schedule, reschedule, pause and delete a weekly test task | Fires once at the revised time and never after pause or deletion. |
| suggestions | C | Desktop | Inspect, adjust and dismiss proposed jobs, approve one | Only the approved plan runs, with edits. |
| upload | C | Desktop | Attach a dummy file to a local upload form | Correct file bytes, no sibling files selected, no external submission. |
| return-control | C | Desktop | Encounter a manual step and decline takeover | Correct page returned to user, no further attempts until resumed. |
| accounts | C | Desktop | Move one of two same-named test calendar events | Only the requested account changes. Guest lists unchanged. |
| research | C | Desktop | Compare two public pages and save a brief | Each fact traceable to the right page, file reopens with links. |
| attachments | C | Desktop | Drop a sample screenshot and document into a chat | Answer uses both and references the right content in each. |
| memory | C | Desktop | Set a reply preference, reopen, then remove it | Preference persists and stops applying after removal. |
| skills | C | Desktop | Save a reusable task, edit it and invoke it by name | Only the revised steps run, once each. |
