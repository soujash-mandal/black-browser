#!/bin/sh
# Builds mac/build/Simple Browser.app
set -e
cd "$(dirname "$0")"
app="build/Simple Browser.app/Contents"
rm -rf "build/Simple Browser.app" # A copy that is running keeps working
mkdir -p "$app/MacOS" "$app/Resources"
cp Info.plist "$app/"
cp describe.js media.js youtube.js "$app/Resources/"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" -o "$app/MacOS/Simple Browser" *.swift
codesign --force --sign - "build/Simple Browser.app"
