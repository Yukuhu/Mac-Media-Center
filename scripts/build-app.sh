#!/usr/bin/env bash
# Builds a development app bundle of the Mac app, `.build/app/Mac Media Center.app`
# (docs/superpowers/specs/2026-12-09-mac-app-shell-design.md). It is signed ad hoc: macOS asks again for every
# permission after each rebuild, and the bundle identifier is not final.
#
# Usage: scripts/build-app.sh
# Exit status: 0 when the bundle is built and its signature verifies; anything else when a step fails.
set -euo pipefail

if [[ $(uname) != Darwin ]]; then
    echo "scripts/build-app.sh builds a macOS app: run it on a Mac." >&2
    exit 2
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

swift build --configuration release --product MacMediaCenter
bin="$(swift build --configuration release --show-bin-path)"
version="$(sed -n 's/.*static let version = "\(.*\)"/\1/p' Sources/MMCMac/MacApp.swift)"
if [[ -z $version ]]; then
    echo "no version in Sources/MMCMac/MacApp.swift" >&2
    exit 1
fi

app=".build/app/Mac Media Center.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/MacMediaCenter" "$app/Contents/MacOS/MacMediaCenter"
# MMCHome looks for its resources here first (HomeResources).
cp -R "$bin/MacMediaCenter_MMCHome.bundle" "$app/Contents/Resources/"
cp scripts/app/Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"

codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
echo "built $app ($version)"
