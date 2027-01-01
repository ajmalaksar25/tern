<h1 align="center">
  <img src="docs/brand/tern.svg" width="178" alt="Tern">
</h1>
<p align="center">Control your Mac by voice or text. Runs locally on Apple silicon.</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/Dark.png">
    <img src="docs/images/Start.png" width="760" alt="Tern Home with Start live, Type a command and the hold-to-talk shortcut">
  </picture>
</p>

<p align="center"><b>“Open Calculator, then press Command N.”</b></p>
<p align="center"><img src="docs/images/Listening.png" width="408" alt="Tern listening to a two-step command"></p>
<p align="center"><img src="docs/images/Working.png" width="408" alt="Tern running the second step with Stop available"></p>

## Start

Apple silicon · macOS 26+ · macOS 27 SDK · Swift 6.4 · Cargo for upstream TinyASR only

```sh
git clone https://github.com/ajmalaksar25/tern.git
cd tern
./build.sh
mkdir -p ~/Applications
ditto build/app.noindex/Tern.app ~/Applications/Tern.app
open ~/Applications/Tern.app
```

Rebuilding often? [Set up local signing](docs/GUIDE.md#keeping-permissions-across-builds) before the first build to keep a consistent app identity.

<img src="docs/images/Idle.png" width="158" alt="Home, live mode, type and quit">

Click the bird to open Tern. Choose **Preview actions** for a first try. The default **Control Mac** mode sends real input.

| Hold to talk | Toggle live | Type a command | Stop |
| :---: | :---: | :---: | :---: |
| ⌃⌥ Space | ⌃⌥ L | ⌃⌥ Return | Esc |

<p align="center">
  <img src="docs/images/History.png" width="48%" alt="History with replay and save controls">
  <img src="docs/images/Workflows.png" width="48%" alt="A saved workflow that opens Calculator and creates a window">
</p>

Tern reads the window in front of you, so “leave the meeting”, “open that link” or “mute me” work by meaning, in any app. It asks before it sends, deletes or pays for anything.

**Telegram TinyASR** transcribes speech. **Apple Intelligence** plans most requests in Automatic. **Blood** binds and checks the steps. **Swift** runs the Mac UI and Freefall actions. Direct commands work without a model.

[Guide and permissions](docs/GUIDE.md) · [Skydive and Clicky benchmark](docs/BENCHMARK.md) · [Build without Cargo](docs/GUIDE.md#tinyasr) · [Voice study](docs/STUDY.md) · [Design system](docs/DESIGN.md) · [Brand assets](docs/brand/) · [Measurements](docs/VERIFICATION.md)
