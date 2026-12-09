#!/usr/bin/env bash
# Publishes a release (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md): builds the app signed with
# the project's identity and carrying the update settings, archives it, signs the archive with the update key, checks
# both signatures, and, once confirmed, publishes the archive and its signature as the GitHub release v<version>.
# Installed apps find it there and install it while the TV is off.
#
# Run it on the Mac that holds the identity and the key, from a clean checkout of main, with gh signed in.
# Usage: scripts/release.sh
# Environment, all optional:
#   MMC_SIGNING_IDENTITY   the identity to sign with (default "Mac Media Center Signing")
#   MMC_UPDATE_KEY_FILE    the update key's private half (default ~/.config/mac-media-center/update-key)
#   MMC_UPDATE_REPOSITORY  owner/name of the repository to publish to (default: the one gh sees here)
# Exit status: 0 when the release is published; anything else when a step fails or publishing is declined.
set -euo pipefail

if [[ $(uname) != Darwin ]]; then
    echo "scripts/release.sh builds a macOS app: run it on a Mac." >&2
    exit 2
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

if [[ -n $(git status --porcelain) ]]; then
    echo "the checkout has changes: a release is built from what is committed" >&2
    exit 1
fi

identity="${MMC_SIGNING_IDENTITY:-Mac Media Center Signing}"
key_file="${MMC_UPDATE_KEY_FILE:-$HOME/.config/mac-media-center/update-key}"
repository="${MMC_UPDATE_REPOSITORY:-$(gh repo view --json nameWithOwner --jq .nameWithOwner)}"

swift build --configuration release --product mmc-release
release_tool="$(swift build --configuration release --show-bin-path)/mmc-release"
public_key="$("$release_tool" public-key --key-file "$key_file")"

MMC_SIGNING_IDENTITY="$identity" MMC_UPDATE_REPOSITORY="$repository" MMC_UPDATE_PUBLIC_KEY="$public_key" \
    scripts/build-app.sh
app=".build/app/Mac Media Center.app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
tag="v$version"

if gh release view "$tag" --repo "$repository" >/dev/null 2>&1; then
    echo "$tag exists already: raise MacApp.version for a new release" >&2
    exit 1
fi

files=".build/release-files"
archive="$files/Mac-Media-Center-$version.zip"
rm -rf "$files"
mkdir -p "$files"
ditto -c -k --keepParent "$app" "$archive"
"$release_tool" sign "$archive" --key-file "$key_file" >"$archive.sig"
"$release_tool" verify "$archive" --signature "$archive.sig" --public-key "$public_key"
codesign --verify --strict "$app"

read -r -p "Publish $tag ($archive) to $repository? [y/N] " answer
if [[ $answer != y && $answer != Y ]]; then
    echo "not published; the files are in $files"
    exit 1
fi
gh release create "$tag" "$archive" "$archive.sig" --repo "$repository" --target "$(git rev-parse HEAD)" \
    --title "$version" --notes "Mac Media Center $version. Installed apps update themselves while the TV is off."
echo "published $tag"
