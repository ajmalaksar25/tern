#!/bin/bash
# Run after building with a local signing identity. Never replace the installed app.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for version in 101 102; do
  app="$work/Tern.app"
  if [[ ! -d "$app" ]]; then ditto build/app.noindex/Tern.app "$app"; fi
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $version" "$app/Contents/Info.plist"
  bash tools/sign.sh "$app"
  codesign -dr - "$app" 2>&1 | grep 'designated =>' > "$work/$version.dr"
  codesign -dvvv "$app" 2>&1 | grep '^CDHash=' > "$work/$version.hash"
done
if cmp -s "$work/101.hash" "$work/102.hash"; then
  echo "The two builds must have different code hashes" >&2
  exit 1
fi
if ! cmp -s "$work/101.dr" "$work/102.dr"; then
  echo "The signing identity changed between builds" >&2
  exit 1
fi
echo "Different code hashes share the same designated requirement"
