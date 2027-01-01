#!/bin/sh
# Builds mac/build/Simple Browser.app
set -e
cd "$(dirname "$0")"
new="build/new/Simple Browser.app" # Put in place only when it is ready, as the open app offers it as an update
app="$new/Contents"
rm -rf build/new
mkdir -p "$app/MacOS" "$app/Resources"
cp Info.plist "$app/"
cp describe.js media.js youtube.js duckduckgo.png google.png bing.png brave.png AppIcon.icns "$app/Resources/"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" -o "$app/MacOS/Simple Browser" *.swift
codesign --force --sign - "$new"
rm -rf "build/Simple Browser.app" # A copy that is running keeps working
mv "$new" build/
rmdir build/new
