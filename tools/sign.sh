#!/bin/bash
# Sign local builds with the same identity whenever one has been configured.
set -euo pipefail
app=${1:?Expected the path to Tern.app}
identity=${TERN_SIGN_ID:-}
config="$HOME/Library/Application Support/Tern/signing-identity"
if [[ -z "$identity" && -f "$config" ]]; then
  identity=$(cat "$config")
  if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
    echo "Invalid Tern signing identity in $config" >&2
    exit 1
  fi
fi
codesign --force --timestamp=none --sign "${identity:--}" --identifier local.slipstream.agent "$app"
codesign --verify --strict "$app"
