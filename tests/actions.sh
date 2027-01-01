#!/bin/bash
# Real clicks on a made-up app, which comes to the front for a few seconds.
# WITH_MODEL=1 adds the parts that need Apple Intelligence.
set -euo pipefail
cd "$(dirname "$0")/.."
if pgrep -x TernRoom >/dev/null; then echo "Another test app is running"; exit 1; fi
swiftc -parse-as-library tests/Room.swift -o build/TernRoom
nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos26 -parse-as-library \
  -I build -I .deps/asr/include -import-objc-header mac/Bridge.h \
  mac/{Agent,Intent,Planner,Windows,Context,Evidence,Access,Tools,Media,AppNames,Browser,Design,HUD,Board,Folders,Desktop,Voice}.swift build/Suffixes.swift tests/Actions.swift \
  build/Freefall{Core,Client}.o build/libslip.a -o build/actions
build/TernRoom &
room=$!
trap 'kill "$room" 2>/dev/null || true' EXIT
build/actions "$room"
