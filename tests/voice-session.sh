#!/bin/bash
# Upstream synthetic voice examples, never user's recordings. Start each
# measurement with a new fixture, then verify its state from a fresh process.
set -euo pipefail
cd "$(dirname "$0")/.."
git -C .deps/freefall show HEAD:tests/fixtures/voice-bench/pause.wav > build/ff-pause.wav
if [ ! -x build/SlipFixture ]; then
  nice -n 12 swiftc -Osize .deps/freefall/app/Sources/FixtureApp/main.swift -o build/SlipFixture
fi
if pgrep -x SlipFixture >/dev/null; then echo 'A fixture is already running' >&2; exit 1; fi
for trial in 1 2 3; do
    build/SlipFixture &
    fixture=$!
    trap 'kill "$fixture" 2>/dev/null || true' EXIT
    sleep 1
    build/tern background --app SlipFixture 'list controls' | grep -F 'No search yet'
    /usr/bin/time -l build/tern background --app SlipFixture --audio build/ff-pause.wav
    build/tern background --app SlipFixture 'list controls' | grep -F 'Results for Jev'
    kill "$fixture"
    wait "$fixture" || true
    trap - EXIT
done
