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
checkpoint() {
    if [[ -n "${TERN_PARITY_EVENTS:-}" ]]; then printf '%s\n' "$1" >>"$TERN_PARITY_EVENTS"; fi
}
fixture_action() { build/tern background --app SlipFixture "$@"; }
fixture_action 'list controls' | grep -F '#1 TextField Search'
fixture_action --workflow $'type #1 "invoice"\nclick the Search button\nclick invoice result 1'
fixture_action 'list controls' | grep -F 'Opened invoice result 1'
build/tern dry-run --app SlipFixture 'right click invoice result 2' | grep -F 'right'
build/tern dry-run --app SlipFixture 'double click invoice result 2' | grep -F 'double'
fixture_action 'list controls' | grep -F 'Results for invoice'
say -o build/result.aiff 'Click invoice result two'
checkpoint 'start speech'
fixture_action --audio build/result.aiff
after=$(fixture_action 'list controls')
grep -E ' StaticText Opened invoice result 2$' <<<"$after"
grep -E ' StaticText Not sent$' <<<"$after"
checkpoint 'pass speech'
if [[ -n "${TERN_PARITY_EVENTS:-}" ]]; then
    checkpoint 'start multistep'
    result=0
    fixture_action --planner 'Search for travel and open the first result. Done when the opened label says Opened travel result 1.' || result=$?
    after=$(fixture_action 'list controls')
    grep -E ' StaticText (Results for |Opened |Not sent|Sent)' <<<"$after"
    [[ $result == 0 ]]
    grep -Eq ' StaticText Results for travel$' <<<"$after"
    grep -E ' StaticText Opened travel result 1$' <<<"$after"
    grep -E ' StaticText Not sent$' <<<"$after"
    checkpoint 'pass multistep'
    exit 0
fi
build/tern guide --app SlipFixture 'circle invoice result 3'
if [ "${WITH_MODEL:-0}" = 1 ]; then
    fixture_action --planner 'Select the third invoice result. Done when the opened label says Opened invoice result 3.'
    fixture_action 'list controls' | grep -F 'Opened invoice result 3'
    fixture_action --planner 'Click the Search button to refresh results, then select the first invoice result. Done when the opened label says Opened invoice result 1.'
    fixture_action 'list controls' | grep -F 'Opened invoice result 1'
    fixture_action 'Look at this window and tell me what search results you see.'
fi
