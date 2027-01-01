#!/bin/bash
# Full duplex on synthetic audio: no microphone, no sound, no events posted.
# Sections: turns room words echo voice. "before" also times the code at another revision.
set -euo pipefail
cd "$(dirname "$0")/.."
asr=${TINYASR_LIB:-.deps/asr/target/release/libtinyasr.a}
build() {
  local out=$1; shift
  nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos26 -Osize -whole-module-optimization -parse-as-library \
    -import-objc-header .deps/asr/include/tinyasr.h "$@" tests/Duplex.swift "$asr" -Xlinker -dead_strip -o "$out"
}
build build/duplex mac/{Speech,Turn,Voice}.swift
if [ -n "${BEFORE:-}" ]; then
  git show "$BEFORE:mac/Speech.swift" > build/SpeechBefore.swift
  # The old Speech.swift carries its own Resampler; this one adds the target format.
  sed 's/AVAudioConverter(from: format, to: Speech.format)/AVAudioConverter(from: format, to: target)/; s/init(_ format: AVAudioFormat) throws {/init(_ format: AVAudioFormat, to target: AVAudioFormat = Speech.format) throws {/' \
    build/SpeechBefore.swift > build/SpeechOld.swift
  build build/duplex-before -D BEFORE build/SpeechOld.swift
fi
exec nice -n 12 python3 tests/duplex.py "$@"
