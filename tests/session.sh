#!/bin/bash
# Plays a hands-free session to Tern in place of the microphone. Nothing is clicked, typed or opened.
#   tests/session.sh                         the cases in tests/sessions, read out by a Mac voice
#   tests/session.sh "… 22.38.05.caf"        a session recorded with Settings → Labs, next to what happened then
set -euo pipefail
cd "$(dirname "$0")/.."
asr=${TINYASR_LIB:-.deps/asr/target/release/libtinyasr.a}
# The speech models are looked up next to the program.
mkdir -p build/spoken
for file in build/app.noindex/Tern.app/Contents/Resources/{en.tzf,vad.onnx,smart_turn.mlmodelc}; do ln -sfh "$PWD/$file" build/spoken/; done
sed 's/@main struct Main/@MainActor struct Main/;s/library = CommandLibrary()/library = CommandLibrary(defaults: UserDefaults(suiteName: SessionChecks.suite)!)/' mac/App.swift > build/Session.swift
echo >> build/Session.swift
cat tests/Session.swift >> build/Session.swift
nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos26 -parse-as-library \
  -I build -I .deps/asr/include -import-objc-header mac/Bridge.h \
  mac/{Agent,Intent,Planner,Windows,Context,Evidence,Access,Tools,Media,AppNames,Browser,Board,Vocabulary,Folders,Desktop,Speech,Turn,Voice,Design,HUD,Library}.swift \
  build/Session.swift build/Suffixes.swift build/Freefall{Core,Client}.o build/libslip.a \
  "$asr" -o build/spoken/session
exec build/spoken/session "$@"
