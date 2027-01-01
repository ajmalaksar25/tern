#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
asr=${TINYASR_LIB:-.deps/asr/target/release/libtinyasr.a}
export BLOOD_JOBS=1
[ -f models/vad.onnx ] && [ -f models/smart_turn.mlmodelc/weights/weight.bin ] && [ -x .deps/blood ] && [ -f "$asr" ] || bash setup.sh
# Spotlight skips .noindex folders, so it only offers the installed Tern.
app=build/app.noindex/Tern.app/Contents
mkdir -p "$app/MacOS" "$app/Resources"
(cd engine && ../.deps/blood check && ../.deps/blood build slip --emit staticlib --opt s --emit-header ../build/engine.h -o ../build/libslip.a)
if [ ! -f "$app/Resources/Tern.icns" ] || [ tools/Icon.swift -nt "$app/Resources/Tern.icns" ] || [ docs/brand/mark.svg -nt "$app/Resources/Tern.icns" ]; then
  nice -n 12 swift tools/Icon.swift build/Tern.iconset
  iconutil -c icns build/Tern.iconset -o "$app/Resources/Tern.icns"
fi
cp docs/brand/{mark,wordmark}.svg "$app/Resources/"
# Reuse Freefall’s pinned IANA suffix list without a Python runtime.
awk '/^aaa / { listing=1; print "let webSuffixes = Set(\"\"\"" }
     /^""".split/ { listing=0; print "\"\"\".split(whereSeparator: { $0.isWhitespace }).map(String.init))" }
     listing' .deps/freefall/src/freefall/tlds.py > build/Suffixes.swift
grep -q webSuffixes build/Suffixes.swift
bash build-swift.sh
nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos26 -Osize -whole-module-optimization -parse-as-library \
  -I build -I .deps/asr/include -import-objc-header mac/Bridge.h \
  mac/{Agent,Intent,Planner,Windows,Context,Evidence,Access,Tools,Media,AppNames,Browser,Board,Vocabulary,Folders,Desktop,Speech,Turn,Voice,Design,HUD,Library,App}.swift build/Suffixes.swift build/Freefall{Core,Client}.o build/libslip.a \
  "$asr" -Xlinker -dead_strip -o "$app/MacOS/Tern"
strip -x "$app/MacOS/Tern"
cp mac/Info.plist "$app/"
cp models/en.tzf models/vad.onnx .deps/THIRD-PARTY-NOTICES.md .deps/UNICODE-LICENSE.txt FREEFALL-LICENSE "$app/Resources/"
cp -R models/smart_turn.mlmodelc "$app/Resources/"
cp models/SMART-TURN-LICENSE "$app/Resources/"
cp .deps/LICENSE "$app/Resources/BLOOD-LICENSE"
cp .deps/asr/LICENSE "$app/Resources/TINYASR-LICENSE"
bash tools/sign.sh build/app.noindex/Tern.app
if [ -L build/slip ]; then unlink build/slip; fi
cat > build/tern <<'LAUNCH'
#!/bin/sh
exec "$(dirname "$0")/app.noindex/Tern.app/Contents/MacOS/Tern" "$@"
LAUNCH
chmod +x build/tern
ln -sf tern build/slip
