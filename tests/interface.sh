#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Compile private views and test harness in the same file, only for testing.
cat mac/Library.swift tests/Interface.swift > build/Interface.swift
nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos26 -parse-as-library \
  -I build build/Interface.swift mac/AppNames.swift mac/Access.swift mac/Vocabulary.swift tests/VocabularyTests.swift mac/Design.swift mac/HUD.swift build/Freefall{Core,Client}.o -o build/interface
cp docs/brand/{mark,wordmark}.svg build/
build/interface
