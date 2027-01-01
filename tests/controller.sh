#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
asr=${TINYASR_LIB:-.deps/asr/target/release/libtinyasr.a}
sed 's/@main struct Main/@MainActor struct Main/;s/library = CommandLibrary()/library = CommandLibrary(defaults: UserDefaults(suiteName: ControllerChecks.suite)!)/' mac/App.swift > build/Controller.swift
echo >> build/Controller.swift
cat tests/Controller.swift >> build/Controller.swift
nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos26 -parse-as-library \
  -I build -I .deps/asr/include -import-objc-header mac/Bridge.h \
  mac/{Agent,Intent,Planner,Windows,Context,Evidence,Access,Tools,Media,AppNames,Browser,Board,Vocabulary,Folders,Desktop,Speech,Turn,Voice,Design,HUD,Library}.swift \
  build/Controller.swift build/Suffixes.swift build/Freefall{Core,Client}.o build/libslip.a \
  "$asr" -o build/controller-checks
build/controller-checks
