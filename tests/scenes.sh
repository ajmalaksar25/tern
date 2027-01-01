#!/bin/bash
# tests/scenes.sh [dev|held|seen|unseen|fresh] [share that must pass]. Needs Apple Intelligence.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 tests/scenes.py > build/scenes.json
nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos26 -parse-as-library \
  -I build -I .deps/asr/include -import-objc-header mac/Bridge.h \
  mac/{Agent,Intent,Planner,Windows,Context,Evidence,Access,Tools,Media,AppNames,Browser,Design,HUD,Board,Folders,Desktop,Voice}.swift build/Suffixes.swift tests/Scenes.swift \
  build/Freefall{Core,Client}.o build/libslip.a -o build/scenes
build/scenes build/scenes.json "${1:-dev}" "${2:-1}"
