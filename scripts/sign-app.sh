#!/usr/bin/env bash
# Signs an app bundle with the project's identity, or ad hoc without one, and checks the signature
# (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md). scripts/build-app.sh signs every build with it; CI
# signs a release's tested build with it (docs/dev/ci-and-releases.md).
#
# Usage: scripts/sign-app.sh <app>
# Environment, all optional:
#   MMC_SIGNING_IDENTITY   the identity to sign with: its name or SHA-1 (scripts/make-signing-identity.sh); ad hoc
#                          without it
#   MMC_SIGNING_KEYCHAIN   the keychain that holds it, if not one macOS searches
# Exit status: 0 when the app is signed and its signature verifies; anything else when a step fails.
set -euo pipefail

if [[ $(uname) != Darwin ]]; then
    echo "scripts/sign-app.sh signs a macOS app: run it on a Mac." >&2
    exit 2
fi
if [[ $# -ne 1 || ! -d $1 ]]; then
    echo "usage: $0 <app>" >&2
    exit 2
fi
app="$1"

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
