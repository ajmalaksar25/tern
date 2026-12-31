#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Local synthetic speech only, no microphone and no event posting.
for phrase in 'Click' 'Copy' 'Double click' 'New tab' 'Paste' 'Save' 'Undo' 'Open Calculator' 'Press Command L' 'Scroll down' 'Open TextEdit'; do
    say -o build/short.aiff "$phrase"
    heard=$(build/tern transcribe build/short.aiff)
    expected=$(build/tern route "$phrase")
    actual=$(build/tern route "$heard")
    printf '%s -> %s -> %s\n' "$phrase" "$heard" "$actual"
    # Speech splits "TextEdit". The launcher joins it again, see tests/check.sh.
    [ -n "$expected" ] && [ "$(echo "$expected" | tr -d ' ' | tr '[:upper:]' '[:lower:]')" = "$(echo "$actual" | tr -d ' ' | tr '[:upper:]' '[:lower:]')" ] || exit 1
done
