#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/outcomes
if [[ " $* " == *" --meeting "* ]]; then
  name=TernMeeting
  ready="Microphone muted"
  source=tests/Meeting.swift
else
  name=SlipFixture
  ready="No search yet"
  source=.deps/freefall/app/Sources/FixtureApp/main.swift
  # Stage Manager can move an inactive fixture offscreen during capture.
  if [[ " $* " == *" --capture "* ]]; then
    sed 's/w.orderFront(nil)/w.level = .floating; w.orderFrontRegardless()/' "$source" >build/outcomes/main.swift
    source=build/outcomes/main.swift
  fi
fi
if pgrep -x "$name" >/dev/null; then echo "Another test fixture is running"; exit 1; fi
if [[ "$name" == TernMeeting ]]; then
  swiftc -parse-as-library "$source" -o "build/$name"
else
  swiftc -Osize "$source" -o "build/$name"
fi
if [[ " $* " == *" --manual "* ]]; then
  echo "Press Control-C to close the test window."
  FIXTURE_ACTIVATE=1 exec "build/$name"
fi
nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos26 -parse-as-library \
  -I build -I .deps/asr/include -import-objc-header mac/Bridge.h \
  mac/{Agent,Intent,Planner,Windows,Context,Evidence,Access,Tools,Media,AppNames,Browser,Design,HUD,Board,Folders,Desktop,Voice}.swift build/Suffixes.swift tests/Outcomes.swift \
  build/Freefall{Core,Client}.o build/libslip.a -o build/outcomes/check
FIXTURE_ACTIVATE=1 "build/$name" &
fixture=$!
trap 'kill "$fixture" 2>/dev/null || true' EXIT
for i in {1..50}; do
  if build/tern background --app "$name" 'list controls' | grep -Fq "$ready"; then break; fi
  sleep .1
done
build/outcomes/check "$fixture" "$@"
