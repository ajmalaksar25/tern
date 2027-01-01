#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
(cd engine && ../.deps/blood check && ../.deps/blood test && ../.deps/blood lint)
python3 tests/neutral.py
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH=tests python3 -m unittest -q test_parity
codesign --verify --strict build/app.noindex/Tern.app
slip=build/tern
"$slip" doctor
"$slip" dry-run 'Open TextEdit. Press Command, N. Type, Hi and then press Delete.' | grep -F 'type "Hi and then press Delete."'
"$slip" dry-run 'Open text edit' | grep -F 'Would open TextEdit'
"$slip" dry-run 'press page down' | grep -F 'press pagedown'
"$slip" dry-run 'Click 100, 200.' | grep -F '3 events'
"$slip" dry-run --lines $'click 10 20 right\nmove 40 20\ndouble 12 13\nscroll 10 20 0 360\ndrag 20 20 35 36\npress cmd+shift+t\nhold shift\nrelease shift\ntype "hello"\npoint 110 120\ncircle 110 120 30\narrow 10 10 70 90\nclear'
if "$slip" dry-run --lines 'click -100 -20'; then exit 1; fi
if "$slip" guide 'click 100 120'; then exit 1; fi
say -o build/command.aiff 'Open Calculator'
"$slip" dry-run --audio build/command.aiff | grep -iF 'open "calculator"'
"$slip" bench
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH=.deps/freefall/src python3 tests/baseline.py
