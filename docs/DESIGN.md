# Tern design system

<img src="images/tern.png" width="96" alt="Mint tern on an ink tile">

The bird’s forked tail stays visible at menu size. The [single-color SVG](brand/mark.svg) supplies the strip, window header and [app icon](../tools/Icon.swift). [Compare Tern, Lilt and Cairn](brand/index.html) locally.

| Token | Light | Dark |
| --- | --- | --- |
| Window | `#F7FAF9` | `#121B1B` |
| Raised controls | `#FFFFFF` | `#213030` |
| Accent text | `#006A5D` | `#70EAD0` |
| Primary button | Ink on mint | Ink on mint |

[Design.swift](../mac/Design.swift) defines the shared styles. Use SF Rounded for titles (34 and 22 pt) and keycaps (12 pt), SF Pro for labels (13 pt), and monospaced text for workflow steps. Keep 26 pt outer gutters and 12 pt editor corners.

<img src="images/Dark.png" width="620" alt="Dark Home showing the static sound ribbon and microphone">

- **Home** keeps the mode and Type controls in a fixed footer. The ribbon is static. Only live audio moves the level meter.
- **History** pairs status symbols with accessible names. **Workflows** reserves the mint button for Run.
- **Voice strip** expands from 158 × 38 to 408 × 48 pt. A stop button remains visible during listening and execution. The strip stays dark over other apps.

<img src="images/Idle.png" width="158" alt="Home, live mode, type and quit">

<img src="images/Listening.png" width="408" alt="Listening with microphone level">

<img src="images/Working.png" width="408" alt="In progress with Stop">

Run `tests/interface.sh` to exercise both appearances, the 660 × 400 pt minimum window, preferences and workflow persistence.
