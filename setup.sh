#!/bin/bash
# Pinned source-only sparse checkouts avoid downloading all TinyASR languages.
set -euo pipefail
cd "$(dirname "$0")"
if [ -n "${TINYASR_LIB:-}" ] && [ ! -r "$TINYASR_LIB" ]; then
  echo "Cannot read TINYASR_LIB: $TINYASR_LIB" >&2
  exit 1
fi
mkdir -p .deps models build
fetch() {
  local out=$1 hash=$2 url=$3
  if [ ! -f "$out" ]; then
    curl -fLsS --retry 3 "$url" -o "$out.part"
    mv "$out.part" "$out"
  fi
  echo "$hash  $out" | shasum -a 256 -c -
}
checkout() {
  local path=.deps/$1 repo=$2 rev=$3
  shift 3
  if [ ! -d "$path/.git" ]; then
    git init -q "$path"
    git -C "$path" remote add origin "https://github.com/$repo.git"
  fi
  if [ "$(git -C "$path" rev-parse HEAD 2>/dev/null || true)" != "$rev" ]; then
    git -C "$path" sparse-checkout set "$@"
    git -C "$path" fetch -q --depth=1 --filter=blob:none origin "$rev"
    git -C "$path" checkout -q --detach FETCH_HEAD
  fi
}
fetch .deps/blood.tar.gz d057a989731a975d68da322a5cee546b72dff5a0553ae9a7df0bf3cdbe2bf028 https://github.com/anomalyco/blood/releases/download/v0.0.26/blood-0.0.26-macos-arm64.tar.gz
if [ ! -x .deps/blood ]; then tar xf .deps/blood.tar.gz -C .deps; fi
checkout asr dkaraush/tinyasr c2e03f26442ab2e4b9e14c3919a85eede2f86d84 src include
checkout freefall walidboulanouar/freefall 07f946267b24154658c5506bef07ae13e83a074e app/Sources src/freefall
base=https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models
fetch .deps/en.gz 5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53 "$base/en-ru-uk.tzf.gz"
fetch .deps/vad.gz 4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13 "$base/silero_vad.onnx.gz"
gzip -dc .deps/en.gz > models/en.tzf
gzip -dc .deps/vad.gz > models/vad.onnx

# Smart Turn v3.2 (BSD-2) ships already compiled for Core ML.
turn=https://huggingface.co/aufklarer/Smart-Turn-v3.2-CoreML/resolve/75f069717f500947195fa1945c46ddb472559cff
mkdir -p models/smart_turn.mlmodelc/analytics models/smart_turn.mlmodelc/weights
fetch models/SMART-TURN-LICENSE db31415d226689aaf6fa6274da0416171edb70ca7ebf97bd3d99d8d8b88cd34e "$turn/LICENSE"
while read -r hash file; do
  fetch "models/smart_turn.mlmodelc/$file" "$hash" "$turn/smart_turn.mlmodelc/$file"
done <<'PINS'
9245ac99889c9d738cba6c89da9e851fd16488bf8effbc15a109d06b401c9383 coremldata.bin
41a6d9ac0f7d01d738e56ecdf4435e55f139591541b7cf1a4dba6b9ce2f1c9ef model.mil
1646746d0029e78d26be065e62602d4f89e51013ec238b653adf7d7d21057f89 analytics/coremldata.bin
b6295316741a0149e1fcab7cdf030e1b9bfb0eef778207accee91a2a9703a39c weights/weight.bin
PINS

# Only upstream TinyASR uses Cargo. The application links its static C ABI.
if [ -z "${TINYASR_LIB:-}" ]; then
  (cd .deps/asr && PATH="$HOME/.cargo/bin:$PATH" nice -n 12 cargo build --offline -j 1 --release --lib --features c-api)
fi
