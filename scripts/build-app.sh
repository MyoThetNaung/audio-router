#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

swift build -c release --product AudioRouter

app="$root/dist/Audio Router.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"

cp "$root/.build/release/AudioRouter" "$app/Contents/MacOS/AudioRouter"
cp "$root/Info.plist" "$app/Contents/Info.plist"
chmod +x "$app/Contents/MacOS/AudioRouter"

mkdir -p "$app/Contents/Resources/Fonts"
cp "$root/Fonts/ProtestGuerrilla-Regular.ttf" "$app/Contents/Resources/Fonts/"
"$root/.build/release/AudioRouter" --write-icon "$app/Contents/Resources"

codesign --force --sign - "$app"

echo "Built $app"
