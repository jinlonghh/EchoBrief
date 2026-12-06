#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release
bin=$(swift build -c release --show-bin-path)
app=".build/音记.app"
mkdir -p "$app/Contents/MacOS"
cp "$bin/Yinji" "$app/Contents/MacOS/Yinji"
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - --identifier io.github.jinlonghh.yinji "$app"
printf '%s\n' "$PWD/$app"
