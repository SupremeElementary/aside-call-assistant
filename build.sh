#!/bin/bash
# Builds Aside.app into ./build and opens it.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Aside"

APP="build/Aside.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/Aside"
cp Support/Info.plist "$APP/Contents/Info.plist"

# Ad-hoc signature: enough to run on this Mac. macOS asks for the
# microphone and audio permissions again after each rebuild.
codesign --force --sign - "$APP"

echo "Built $APP"
if [[ "${1:-}" != "--no-open" ]]; then open "$APP"; fi
