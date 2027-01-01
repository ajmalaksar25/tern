#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos26 -parse-as-library \
  -I build -I .deps/asr/include -import-objc-header mac/Bridge.h \
  mac/{Agent,Intent,Planner,Windows,Context,Evidence,Access,Tools,Media,AppNames,Browser,Design,HUD,Board,Folders,Desktop,Voice}.swift build/Suffixes.swift tests/BoardTests.swift tests/Interruption.swift build/Freefall{Core,Client}.o build/libslip.a -o build/interruption
build/interruption
