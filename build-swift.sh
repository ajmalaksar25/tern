#!/bin/bash
set -euo pipefail
src=.deps/freefall/app/Sources
mkdir -p build
for name in FreefallCore FreefallClient; do
  extra=""
  if [ "$name" = FreefallClient ]; then extra=mac/DrawClock.swift; fi
  if [ "$extra" -nt "build/$name.o" ] || [ ! -e "build/$name.o" ] || [ -n "$(find "$src/$name" -name '*.swift' -newer "build/$name.o" -print -quit)" ]; then
    nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos14 -Osize -whole-module-optimization -I build -module-name "$name" -parse-as-library -emit-module -emit-module-path "build/$name.swiftmodule" -emit-object -o "build/$name.o" $(find "$src/$name" -name '*.swift' | sort) $extra
  fi
done
