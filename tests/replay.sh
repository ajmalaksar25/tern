#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
asr=${TINYASR_LIB:-.deps/asr/target/release/libtinyasr.a}
nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos26 -Osize -whole-module-optimization -parse-as-library \
  -import-objc-header .deps/asr/include/tinyasr.h mac/{Speech,Turn,Voice}.swift mac/Vocabulary.swift tests/Replay.swift \
  "$asr" -Xlinker -dead_strip -o build/replay
exec nice -n 12 python3 tests/replay.py "$@"
