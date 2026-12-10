#!/usr/bin/env bash
# Builds the Mac app's bundle, `.build/app/Mac Media Center.app`
# (docs/superpowers/specs/2026-12-09-mac-app-shell-design.md). A development build is signed ad hoc: macOS asks again
# for every permission after each rebuild. A release build is signed with the project's identity and carries the
# update settings (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md); scripts/release.sh makes those.
#
# Usage: scripts/build-app.sh
# Environment, all optional:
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

if [[ -n ${MMC_SIGNING_IDENTITY:-} ]]; then
    identity="$MMC_SIGNING_IDENTITY"
    keychain=()
    if [[ -n ${MMC_SIGNING_KEYCHAIN:-} ]]; then keychain=("$MMC_SIGNING_KEYCHAIN"); fi
    # codesign finds an identity by name only if macOS trusts its certificate for code signing, which it does not
    # trust a self-signed one for; by its certificate's SHA-1 it finds any.
    if [[ ! $identity =~ ^[0-9A-Fa-f]{40}$ ]]; then
        identity="$(security find-certificate -c "$identity" -Z ${keychain[@]+"${keychain[@]}"} 2>/dev/null |
            sed -n 's/^SHA-1 hash: //p' | head -1)"
        if [[ -z $identity ]]; then
            echo "no certificate named \"$MMC_SIGNING_IDENTITY\": scripts/make-signing-identity.sh makes it" >&2
            exit 1
        fi
    fi
    keychain_option=()
    if [[ -n ${MMC_SIGNING_KEYCHAIN:-} ]]; then keychain_option=(--keychain "$MMC_SIGNING_KEYCHAIN"); fi
    codesign --force --sign "$identity" ${keychain_option[@]+"${keychain_option[@]}"} --timestamp=none "$app"
else
    codesign --force --sign - --timestamp=none "$app"
fi
codesign --verify --strict --verbose=2 "$app"
# What macOS ties permissions to: the certificate's hash for a release, the code's hash for an ad hoc build.
codesign --display --requirements - "$app" 2>/dev/null | sed -n 's/^designated => /designated requirement: /p'
echo "built $app ($version)"
