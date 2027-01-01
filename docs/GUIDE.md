# Using Tern

## Permissions

Open **Settings → Permissions** and choose **Set up**. Tern opens the right page of System Settings for each permission that’s missing, keeps the steps on top of it and moves on once the switch is on. macOS has no way for an app to grant these itself, or all in one click.

| Permission | Why |
| --- | --- |
| Microphone | Hear you while you talk or use Live |
| Control apps | Read, press and type for you, and stop when you take over |
| Screen Recording | See pictures and video on screen |

**If macOS keeps asking about each app.** Since macOS 27.3, an app can control every app or only the ones you pick. With only some picked, macOS asks about each new one. Choose **Allow every app** in Permissions, or do it by hand:

1. Open **System Settings → Privacy & Security → System & App Protection Override**.
2. If Tern is in the list, select it and click **−**.
3. Click **+** and choose Tern.
4. Choose **Override System Protections**, click **OK** on every line, then **Allow**.

To keep Tern to some apps, pick **Choose Apps** instead and set each one to **Always**. Tern then asks before it uses another app and waits for your answer. Choose **Show** if the question is hidden. If you answered **Not Now** before, macOS may not ask again, and Tern says it isn’t allowed. With only some apps allowed, Tern can’t list the tabs of the others, and only the pointer, **Esc** and **Stop** interrupt it.

## Keeping permissions across builds

Run `./tools/local-signing.sh` once before `./build.sh` to opt in. It creates a local code-signing identity in your login keychain. The build stores only its certificate fingerprint in Application Support. To use an existing identity, set `TERN_SIGN_ID` instead. Unconfigured builds use ad hoc signing.

After switching identities, macOS may show an old grant. If a switch is already on but access is missing, switch Tern off and on again, then quit and reopen it.

## Controls

<img src="images/Idle.png" alt="Home, live mode, type and quit" width="158">

Click the bird for Home, the waveform for Live, the keyboard to type, or the power button to quit Tern. **⌘W** closes the window. Tern stays in the Dock and ⌘Tab until you quit with **⌘Q**. Hide the strip from the menu bar.

- Hold **⌃⌥ Space** and release to submit one request.
- Press **⌃⌥ L** to talk hands-free. Say “Stop listening” to end the session.
- Press **⌃⌥ Return** from any app or **⌘K** in Tern to type a command. Return submits. Esc dismisses the box.
- In Tern, **⌘1**, **⌘2** and **⌘3** open Home, History and Workflows. **⌘F** searches History. **⌘,** opens Settings.
- Click **Stop** or press **Esc** to interrupt. Using the mouse or keys yourself also ends the task, but hands-free keeps listening. If pointer drift stops commands, choose **Settings → Takeover → Assistive**. Events already sent cannot be recalled.

### Hands-free

- **Talk over it.** Tern keeps listening while it works and speaks.
- **“And then…”** waits for the current task and runs after it. Anything else you ask for replaces it.
- **“Wait”, “no” or “stop”** stops at once. “Continue” picks the task up again.
- **“Try again”** repeats the last request, also after it failed.
- **“No, that’s wrong. Scroll down.”** Tern does the part that asks for something.
- **Spell a name** if Tern gets it wrong: “Z, O, R, V, A, dot, in”. It corrects the tab it just opened and remembers the address in **Settings → Dictionary**.
- **“Okay”, “alright”** and talk that isn’t for Tern don’t stop the work.

Tern notices when you stop speaking by listening for a voice, so a fan doesn’t get in the way. People talking close by still can: their words may end up in your request.

Use **Preview actions** to inspect the plan first. A planner preview shows only the next step.

| Mode | Example | Effect |
| --- | --- | --- |
| Preview actions | Open Calculator, then press Command N | Show the plan |
| Control Mac | Click the Search button | Act in the foreground |
| Background | List controls | Inspect a target app |
| Guide | Circle Archive | Mark the matching control |

Choose **Show last result** for details. Use **Again** to repeat the last successful request.

## What to ask for

Say what you want, not where to click. Tern reads the names of the controls, windows and text on screen and works out the steps on this Mac.

- **The app in front** — “Leave the meeting”, “mute me”, “turn my camera off”, “make this picture look better”. Names don’t have to match. If a click opens a question, such as leave or end for all, Tern answers it from your request. If nothing fits, it moves the pointer over the window to bring up hidden controls.
- **Another window** — “Go back to the budget spreadsheet”, “hang up the call” while you are in another app.
- **Where something is** — “Where do I sign in?”, “find the export button”. Tern points at it and doesn’t press it.
- **What you can see** — “Open that link”, “remind me about this on Tuesday”, “search for flights to there”.
- **Writing** — “Write a short letter to Alex in Pages”, “save it as fish.html in the trips folder on the Desktop, then open it in Safari”. Tern won’t replace an existing file.
- **Files** — “Open plan.pdf in Preview”, “rename the photos in Desktop/trip to trip-1 to trip-5”. Say “undo” to put the names back.
- **Video** — “Go to the frame where the screen turns red”, “find the scene where it says Thank you”, “go to the part where a dog appears”. Works in players that name their file and have a timeline, such as QuickTime Player. Ask for the moment on its own, without “and then…”.
- **Tables** — “Copy the table from sales.pdf into a new TextEdit document”. Reads PDFs and pictures. The first time takes about half a minute while macOS prepares its reader.
- **Mac settings and menus** — “Turn on Dark Mode”, “volume to 40”, “enter full screen”.
- **Reminders** — “Remind me to call the bank tomorrow at 9”. macOS asks for access the first time.

## Before it sends, deletes or pays

Tern shows what it is about to do and waits. Press **⌃⌥ Return** or say “yes” to go ahead, **Esc** or “no” to stop. Nothing else asks. In the terminal, add `--yes` after `drive` to approve in advance.

If an app stops answering, Tern says so. Usually macOS is waiting for your reply to a question about that app.

## Follow-ups

- In **Guide**, try “Underline the invoice number” or “Draw an arrow to the Search button.” For numbered instructions, ask “Show me how to find an invoice.”
- In **Control Mac**, “Click that one” refers to the last marked control in the same window. “Click this” uses selection or focus. “Pick the second one” needs a recognizable list.
- Correct a browser request with “Use this tab.” Say “Continue” to go on with an unfinished request or workflow. **Stop** clears the session. Closing Tern loses unfinished work.
- Teach a spelling with “When I say one set, I mean WhatsApp.” Review or remove it in **Settings → Dictionary**. Corrections apply after transcription.

## Finder

Try “Open my files and go to Documents, then go to the Annual Reports folder”, or “Open the Annual Reports folder in Documents.” Tern checks each level and opens the final folder once. Spoken spaces can match underscores and hyphens. If two names match, type the exact spelling.

## Fix a misheard app

Filter **History** by Typed, Voice or Unfinished. Select a row to see the full command and outcome. The circular arrow runs it again. Use **… → Edit command** to change it first.

Older commands without an input type appear under **All**. The trash button clears all history after confirmation, including hidden rows.

New entries show how a command started and what interrupted it. Detailed errors stay in memory for this session.

For repeat errors, use **Settings → App name corrections**. Enter just the name Tern heard and the intended app. Save to add or replace a correction. Corrections stay on this Mac and apply to app launches. Dictation and raw command lines stay literal.

“Open” uses what is already on your Mac:

- **“Open Spotify”** opens the app if it is installed, even if the name was slightly misspelled.
- **“Open Spotify website”** opens the site, even if the app is installed.
- **“Open example.org”** opens that site’s web app if you installed one from a browser, or else the site.
- **A name that is not on your Mac** opens the website if Tern is sure of its address, or else a web search for the name.

**Preview actions** shows the destination without opening it.

## Workflows

Choose **History → … → Save as Workflow**, or **Workflows → +**. Give it a unique name and enter one command per line. Click **Run** or say “Run workflow” followed by its name.

```text
Open TextEdit
Press Command N
Type "Hello" then press Return
```

Unquoted text after “type” stays literal through the end of that line. Speech recognition can change casing and punctuation. Type exact strings when they matter.

Requests stay in memory unless you enable **Keep history on this Mac**. Turning it off removes saved history. Workflows save locally and independently, including dictated text. Tern does not keep audio or screen images unless you turn on recording in Labs.

## Labs

Experiments for testing Tern. They are off by default and can change or disappear.

**Settings → Labs → Record sessions for replay** keeps the sound of each session and what Tern did, in `~/Library/Application Support/Tern/Recordings`. That includes anyone else in the room. Nothing leaves this Mac. Delete the files whenever you like.

To play one back to Tern in place of the microphone, without clicking anything:

```sh
tests/session.sh "$HOME/Library/Application Support/Tern/Recordings/<name>.caf"
```

It shows what happened then next to what happens now. Without a file it reads the cases in `tests/sessions` aloud and checks the results.

## Terminal

```sh
build/tern doctor
build/tern route 'Select all, then copy'
build/tern dry-run 'Open Safari then press Command L'
build/tern transcribe recording.aiff
build/tern dry-run --audio recording.aiff
build/tern background --app TextEdit 'list controls'
build/tern guide 'circle 400 300 45'
build/tern dry-run --workflow $'open Calculator\npress Command N'
build/tern dry-run --lines $'move 120 180\nclick 120 180 right\ndrag 120 180 420 320\npress cmd+z'
```

Use `drive` for real input. CLI tasks have no menu-bar takeover monitor. `--lines` accepts Freefall commands. Coordinates start at the top left of the pointer’s display. Refresh control IDs after each action. Region OCR and clipboard copies include any visible window in the rectangle.

## TinyASR

The [Blood engine](../engine) parses commands, recognizes session controls, resolves names, advances ordered goals and checks completion. [Swift](../mac) connects the UI, audio and [Freefall executor](https://github.com/walidboulanouar/freefall/tree/07f946267b24154658c5506bef07ae13e83a074e/app/Sources).

[Telegram’s model](https://huggingface.co/TelegramMessenger/TinyASR) runs through [TinyASR’s Rust library](https://github.com/dkaraush/tinyasr/tree/c2e03f26442ab2e4b9e14c3919a85eede2f86d84). Setup uses Cargo with Rust 2024 support to compile that dependency. Subsequent app builds link its C interface. To skip Cargo entirely during setup and build, supply that revision’s arm64 macOS static library with the `c-api` feature.

```sh
export TINYASR_LIB=/absolute/path/to/libtinyasr.a
./build.sh
```

The first build downloads pinned sources, Blood and verified model files. The installed app runs offline. Speech uses English, one decoding thread and beam 4 by default. **Faster** uses beam 1. File transcription uses greedy decoding.

## Limits

**Direct commands only** skips Apple Intelligence. In **Automatic**, the Mac model plans most requests when available. Blood matches tools to your words and checks step order before execution. Stop, single shortcuts and literal dictation stay immediate. Without the model, direct commands still work. **Show last result** shows the model’s choices. A failed lookup can be retried without repeating completed actions. Visual questions need macOS 27 and a compatible model. Custom controls and background windows vary by app.

[Skydive](https://openai.com/index/meet-skydive/) inspired the interaction. Tern handles one request at a time and keeps short session context. It has no continuous video reasoning. The on-device model is small and sometimes picks the wrong control, mostly when an app uses unusual names. A model can misread screen text or report success early. Check important results.

[Voice study](STUDY.md) · [Tests and measurements](VERIFICATION.md) · [Home](../README.md)
