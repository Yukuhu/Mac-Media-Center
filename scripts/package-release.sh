#!/usr/bin/env bash
# Packages a signed app as a release's two files (docs/superpowers/specs/2026-12-10-ci-and-releases-design.md):
# Mac-Media-Center-<version>.zip, made with ditto, and Mac-Media-Center-<version>.zip.sig, its signature with the
# update key. Then checks what the updater checks before installing: the archive's signature with the key's public
# half, the public half the app carries, and the app's code signature. CI's "Sign the release" job runs it; it also
# packages an app by hand, for a test.
#
# Usage: scripts/package-release.sh <app> <key-file> <folder>
#   app       the signed app (scripts/build-app.sh, scripts/sign-app.sh)
#   key-file  the update key's private half (mmc-release keygen)
#   folder    where the two files go; made if missing
# Environment:
#   MMC_RELEASE_TOOL  mmc-release to use; built in release mode if not given
# Prints the archive's path last. Exit status: 0 when both files are written and every check passes.
set -euo pipefail

if [[ $(uname) != Darwin ]]; then
    echo "scripts/package-release.sh packages a macOS app: run it on a Mac." >&2
    exit 2
fi
if [[ $# -ne 3 || ! -d $1 || ! -f $2 ]]; then
    echo "usage: $0 <app> <key-file> <folder>" >&2
    exit 2
fi
app="$1"
key_file="$2"
folder="$3"

tool="${MMC_RELEASE_TOOL:-}"
if [[ -z $tool ]]; then
    swift build --configuration release --product mmc-release >&2
    tool="$(swift build --configuration release --show-bin-path)/mmc-release"
fi

info="$app/Contents/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw "$info")"
public_key="$("$tool" public-key --key-file "$key_file")"
# An app that carried another key would refuse every later release signed with this one.
carried="$(plutil -extract MMCUpdatePublicKey raw "$info" 2>/dev/null || true)"
if [[ $carried != "$public_key" ]]; then
    echo "the app carries another update key than the key file's: build it with MMC_UPDATE_PUBLIC_KEY=$public_key" >&2
    exit 1
fi
codesign --verify --strict "$app"

mkdir -p "$folder"
archive="$folder/Mac-Media-Center-$version.zip"
rm -f "$archive" "$archive.sig"
ditto -c -k --keepParent "$app" "$archive"
"$tool" sign "$archive" --key-file "$key_file" >"$archive.sig"
"$tool" verify "$archive" --signature "$archive.sig" --public-key "$public_key" >&2
echo "$archive"
