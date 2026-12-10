#!/usr/bin/env bash
# Builds the Mac app's bundle, `.build/app/Mac Media Center.app`
# (docs/superpowers/specs/2026-12-09-mac-app-shell-design.md). A development build is signed ad hoc: macOS asks again
# for every permission after each rebuild. A release build is signed with the project's identity and carries the
# update settings (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md); CI makes those
# (docs/dev/ci-and-releases.md).
#
# Usage: scripts/build-app.sh
# Environment, all optional:
#   MMC_VERSION            the version, major.minor.patch (CI's, from the release); else the latest v* tag's, else 0.0.0
#   MMC_SIGNING_IDENTITY   the identity to sign with: its name or SHA-1 (scripts/make-signing-identity.sh)
#   MMC_SIGNING_KEYCHAIN   the keychain that holds it, if not one macOS searches
#   MMC_UPDATE_REPOSITORY  owner/name of the GitHub repository whose releases the app updates from
#   MMC_UPDATE_PUBLIC_KEY  the update key's public half (mmc-release keygen); given with MMC_UPDATE_REPOSITORY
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
version="${MMC_VERSION:-}"
if [[ -z $version ]]; then
    tag="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)"
    version="${tag#v}"
fi
version="${version:-0.0.0}"
# What the updater reads (AppVersion): three whole numbers.
if [[ ! $version =~ ^[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}$ ]]; then
    echo "the version \"$version\" is not major.minor.patch" >&2
    exit 1
fi

app=".build/app/Mac Media Center.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/MacMediaCenter" "$app/Contents/MacOS/MacMediaCenter"
# MMCHome looks for its resources here first (HomeResources).
cp -R "$bin/MacMediaCenter_MMCHome.bundle" "$app/Contents/Resources/"
info="$app/Contents/Info.plist"
cp scripts/app/Info.plist "$info"
# The launchd agent the setup registers: it opens the app at login and again after a crash.
agents="$app/Contents/Library/LaunchAgents"
mkdir -p "$agents"
cp scripts/app/io.github.mac-media-center.app.agent.plist "$agents/"
plutil -lint "$agents/io.github.mac-media-center.app.agent.plist"
plutil -replace CFBundleShortVersionString -string "$version" "$info"
plutil -replace CFBundleVersion -string "$version" "$info"
# The update settings: both or neither. A build without them does not update itself.
if [[ -n ${MMC_UPDATE_REPOSITORY:-} || -n ${MMC_UPDATE_PUBLIC_KEY:-} ]]; then
    if [[ -z ${MMC_UPDATE_REPOSITORY:-} || -z ${MMC_UPDATE_PUBLIC_KEY:-} ]]; then
        echo "MMC_UPDATE_REPOSITORY and MMC_UPDATE_PUBLIC_KEY go together" >&2
        exit 1
    fi
    plutil -replace MMCUpdateRepository -string "$MMC_UPDATE_REPOSITORY" "$info"
    plutil -replace MMCUpdatePublicKey -string "$MMC_UPDATE_PUBLIC_KEY" "$info"
fi
plutil -lint "$info"

# Signed with the identity if one is named, else ad hoc.
scripts/sign-app.sh "$app"
echo "built $app ($version)"
