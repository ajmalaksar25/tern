# Tern design system

<img src="images/tern.png" width="96" alt="Ink tern on a mint tile">

The wing’s diagonal cut repeats in the **T**. Use the [bird](brand/mark.svg) alone for compact controls. On Home, pair it with the [lettering](brand/wordmark.svg) and leave a quarter of the bird’s width between them. Keep the name clear of status text.

[Brand sheet](brand/index.html) · [Adaptive logo](brand/tern.svg) · [Favicon](brand/favicon.svg) · [Mac icon](../tools/Icon.swift)

| Token | Light | Dark |
| --- | --- | --- |
| Window | `#F7FAF9` | `#121B1B` |
| Raised controls | `#FFFFFF` | `#213030` |
| Accent text | `#006A5D` | `#70EAD0` |
| Primary button | Ink on mint | Ink on mint |

[Design.swift](../mac/Design.swift) defines the shared styles. Use SF Rounded for titles (34 and 22 pt) and keycaps (12 pt), SF Pro for labels (13 pt), and monospaced text for workflow steps. Keep 26 pt outer gutters and 12 pt editor corners.

<img src="images/Dark.png" width="620" alt="Dark Home with voice and text commands">

- **Home** pairs Start live with Type a command. Keep the mode and hold-to-talk shortcut in the footer. Show audio levels only while listening.
- **History** shows the command above its source, outcome and reason. Pair status symbols with text. **Workflows** reserves the mint button for Run.
- **Voice strip** expands from 158 × 38 to 408 × 48 pt. A stop button remains visible during listening and execution. The strip stays dark over other apps.

<img src="images/Idle.png" width="158" alt="Home, live mode, type and quit">

<img src="images/Listening.png" width="408" alt="Listening with microphone level">

<img src="images/Working.png" width="408" alt="In progress with Stop">

Run `tests/interface.sh` to exercise both appearances, the 660 × 400 pt minimum window, preferences and workflow persistence.
