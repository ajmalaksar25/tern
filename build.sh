#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.cargo/bin:$PATH" BLOOD_JOBS=1
[ -f models/vad.onnx ] && [ -x .deps/blood ] || bash setup.sh
app=build/Slipstream.app/Contents
mkdir -p "$app/MacOS" "$app/Resources"
(cd engine && ../.deps/blood check && ../.deps/blood build slip --emit staticlib --opt s --emit-header ../build/engine.h -o ../build/libslip.a)
(cd .deps/asr && nice -n 12 cargo build -j 1 --release --lib --features c-api)
bash build-swift.sh
nice -n 12 swiftc -swift-version 5 -target arm64-apple-macos26 -Osize -whole-module-optimization -parse-as-library \
  -I build -I .deps/asr/include -import-objc-header mac/Bridge.h \
  mac/{Agent,Desktop,Speech,HUD,Library,App}.swift build/Freefall{Core,Client}.o build/libslip.a \
  .deps/asr/target/release/libtinyasr.a -Xlinker -dead_strip -o "$app/MacOS/Slipstream"
strip -x "$app/MacOS/Slipstream"
cp mac/Info.plist "$app/"
cp models/en.tzf models/vad.onnx .deps/THIRD-PARTY-NOTICES.md .deps/UNICODE-LICENSE.txt FREEFALL-LICENSE "$app/Resources/"
cp .deps/LICENSE "$app/Resources/BLOOD-LICENSE"
cp .deps/asr/LICENSE "$app/Resources/TINYASR-LICENSE"
codesign --force --sign - --identifier local.slipstream.agent build/Slipstream.app
if [ -L build/slip ]; then unlink build/slip; fi
cat > build/slip <<'LAUNCH'
#!/bin/sh
exec "$(dirname "$0")/Slipstream.app/Contents/MacOS/Slipstream" "$@"
LAUNCH
chmod +x build/slip
