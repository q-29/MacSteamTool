#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

ROOT="$(cd ../.. && pwd)"
APP="$ROOT/outputs/TrackpadFireProbe.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp ".build/release/TrackpadFireProbe" "$APP/Contents/MacOS/TrackpadFireProbe"
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

echo "Built $APP"
echo "Open it with: open \"$APP\""
