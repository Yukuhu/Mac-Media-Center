#!/usr/bin/env bash
# Imports the app's signing identity, a .p12 (scripts/make-signing-identity.sh, or exported from Keychain Access), into
# a new keychain that codesign uses without asking, and trusts its certificate for code signing as administrator. For
# CI's runners, which are thrown away after the job (docs/dev/ci-and-releases.md): delete the keychain when done.
#
# Usage: scripts/ci/import-signing-identity.sh <keychain> <p12>
# Environment, both required:
#   MMC_P12_PASSWORD       the .p12's passphrase
#   MMC_KEYCHAIN_PASSWORD  the password for the new keychain
# Prints the certificate's SHA-1, which scripts/sign-app.sh signs with, as the last line. Exit status: 0 when imported.
set -euo pipefail

if [[ $(uname) != Darwin ]]; then
    echo "scripts/ci/import-signing-identity.sh imports into a macOS keychain: run it on a Mac." >&2
    exit 2
fi
if [[ $# -ne 2 || ! -f $2 ]]; then
    echo "usage: $0 <keychain> <p12>" >&2
    exit 2
fi
if [[ -z ${MMC_P12_PASSWORD:-} || -z ${MMC_KEYCHAIN_PASSWORD:-} ]]; then
    echo "MMC_P12_PASSWORD and MMC_KEYCHAIN_PASSWORD are needed" >&2
    exit 2
fi
keychain="$1"
p12="$2"

security create-keychain -p "$MMC_KEYCHAIN_PASSWORD" "$keychain"
# No timeout: a long job does not find its keychain locked.
security set-keychain-settings "$keychain"
security unlock-keychain -p "$MMC_KEYCHAIN_PASSWORD" "$keychain"
# The keychain is searched, so that codesign finds the identity's certificate chain.
# shellcheck disable=SC2046 # one keychain path per word, as security prints them
security list-keychains -d user -s "$keychain" $(security list-keychains -d user | tr -d '"')
security import "$p12" -k "$keychain" -P "$MMC_P12_PASSWORD" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$MMC_KEYCHAIN_PASSWORD" "$keychain" >/dev/null

certificate="$(mktemp)"
trap 'rm -f "$certificate"' EXIT
security find-certificate -a -p "$keychain" >"$certificate"
# Trusting it for this user would ask for a password: CI trusts it as administrator instead.
sudo security add-trusted-cert -d -r trustRoot -p codeSign -k "$keychain" "$certificate"
sha1="$(security find-certificate -a -Z "$keychain" | sed -n 's/^SHA-1 hash: //p' | head -1)"
if [[ -z $sha1 ]]; then
    echo "the .p12 holds no certificate" >&2
    exit 1
fi
echo "$sha1"
