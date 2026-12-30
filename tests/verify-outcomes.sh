#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/engine"
cp engine/*.blood "$tmp/engine/"
blood=$PWD/.deps/blood
"$blood" --version
(cd "$tmp/engine" && BLOOD_JOBS=1 "$blood" build slip --emit staticlib --opt s --emit-header ../engine.h -o ../libslip.a)
cc -O2 -Wall -I"$tmp" tests/outcomes.c "$tmp/libslip.a" -o "$tmp/check"
"$tmp/check"
