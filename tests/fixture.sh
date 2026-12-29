#!/bin/bash
# Activates a temporary test window. All background actions target that process.
set -euo pipefail
cd "$(dirname "$0")/.."
swiftc -Osize .deps/freefall/app/Sources/FixtureApp/main.swift -o build/SlipFixture
if pgrep -x SlipFixture >/dev/null; then echo 'A fixture is already running' >&2; exit 1; fi
FIXTURE_ACTIVATE=1 build/SlipFixture &
fixture=$!
trap 'kill "$fixture" 2>/dev/null || true' EXIT
sleep 1
fixture_action() { build/slip background --app SlipFixture "$@"; }
fixture_action 'list controls' | grep -F '#1 TextField Search'
fixture_action --workflow $'type #1 "invoice"\nclick the Search button\nclick invoice result 1'
fixture_action 'list controls' | grep -F 'Opened invoice result 1'
build/slip dry-run --app SlipFixture 'right click invoice result 2' | grep -F 'right'
build/slip dry-run --app SlipFixture 'double click invoice result 2' | grep -F 'double'
fixture_action 'list controls' | grep -F 'Results for invoice'
say -o build/result.aiff 'Click invoice result two'
fixture_action --audio build/result.aiff
fixture_action 'list controls' | grep -F 'Opened invoice result 2'
build/slip guide --app SlipFixture 'circle invoice result 3'
if [ "${WITH_MODEL:-0}" = 1 ]; then
    fixture_action --planner 'Select the third invoice result. Done when the opened label says Opened invoice result 3.'
    fixture_action 'list controls' | grep -F 'Opened invoice result 3'
    fixture_action --planner 'Click the Search button to refresh results, then select the first invoice result. Done when the opened label says Opened invoice result 1.'
    fixture_action 'list controls' | grep -F 'Opened invoice result 1'
    fixture_action 'Look at this window and tell me what search results you see.'
fi
