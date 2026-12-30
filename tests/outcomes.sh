#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/outcomes
nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos26 -parse-as-library \
  -I build -I .deps/asr/include -import-objc-header mac/Bridge.h \
  mac/{Agent,Intent,AppNames,Browser,Design,HUD,Board,Folders,Desktop}.swift build/Suffixes.swift tests/Outcomes.swift \
  build/Freefall{Core,Client}.o build/libslip.a -o build/outcomes/check
fixture_source=.deps/freefall/app/Sources/FixtureApp/main.swift
# Stage Manager can move an inactive fixture offscreen during capture.
# Float only the disposable test window, keeping its controls unchanged.
if [[ " $* " == *" --capture "* ]]; then
  sed 's/w.orderFront(nil)/w.level = .floating; w.orderFrontRegardless()/' "$fixture_source" >build/outcomes/main.swift
  fixture_source=build/outcomes/main.swift
fi
swiftc -Osize "$fixture_source" -o build/SlipFixture
if pgrep -x SlipFixture >/dev/null; then echo "Another test fixture is running"; exit 1; fi
FIXTURE_ACTIVATE=1 build/SlipFixture &
fixture=$!
trap 'kill "$fixture" 2>/dev/null || true' EXIT
for i in {1..50}; do
  if build/tern background --app SlipFixture 'list controls' | grep -Fq 'No search yet'; then break; fi
  sleep .1
done
build/outcomes/check "$fixture" "$@"
