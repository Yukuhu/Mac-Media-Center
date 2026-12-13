#!/usr/bin/env bash
# Signs and packages a release (docs/dev/ci-and-releases.md): the app "Build and test on macOS" built, signed with the
# project's identity, then archived, the archive signed with the update key. CI's "Sign the release" job runs it with
# the release's secrets; every run that builds the app, on every push to main and every pull request that changes
# code, rehearses it with a throwaway identity and update key.
#
# Usage: scripts/ci/sign-release.sh <unsigned> <folder>
#   unsigned  what "Keep the app for signing" keeps: app.zip, the app zipped with ditto, and mmc-release
#   folder    where the release's two files go (scripts/package-release.sh); made if missing
# Environment, all required, the secrets only ever from here:
#   P12               the identity's .p12, in base64 (the secret MMC_SIGNING_IDENTITY_P12)
#   MMC_P12_PASSWORD  its passphrase (MMC_SIGNING_IDENTITY_PASSWORD)
#   UPDATE_KEY        the update key's private half, its key file's one line (MMC_UPDATE_KEY)
#   PUBLIC_KEY        the key's public half, which the app carries (the variable MMC_UPDATE_PUBLIC_KEY)
#   VERSION           the release's version, which the app's must be
# Prints the archive's path last. Exit status: 0 when both files are written and every check passes; 1 when a check
# fails; 2 off a Mac or without an input.
set -euo pipefail

if [[ $(uname) != Darwin ]]; then
    echo "scripts/ci/sign-release.sh signs a macOS app: run it on a Mac." >&2
    exit 2
fi
if [[ $# -ne 2 || ! -f $1/app.zip || ! -f $1/mmc-release ]]; then
    echo "usage: $0 <unsigned> <folder>, where <unsigned> holds app.zip and mmc-release" >&2
    exit 2
fi
missing=""
for name in P12 MMC_P12_PASSWORD UPDATE_KEY PUBLIC_KEY VERSION; do
    if [[ -z ${!name:-} ]]; then missing="$missing $name"; fi
done
if [[ -n $missing ]]; then
    echo "needed in the environment:$missing" >&2
    exit 2
fi
# The secrets stay in the script's own variables: no command it runs gets them in its environment, and only the import
# gets the passphrase.
p12="$P12" p12_password="$MMC_P12_PASSWORD" private_key="$UPDATE_KEY"
unset P12 MMC_P12_PASSWORD UPDATE_KEY
# A variable pasted in GitHub's settings can end in a line break, which is no part of the key: base64 has no spaces.
PUBLIC_KEY="${PUBLIC_KEY//[[:space:]]/}"
unsigned="$1"
folder="$2"
here="$(cd "$(dirname "$0")" && pwd)"
scripts="$(dirname "$here")"

# Whatever happens, neither the identity nor the key outlives the script: they are written only into this folder, which
# only its owner may read, and which goes with the keychain.
umask 077
temporary="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
work="$(mktemp -d "${temporary%/}/sign-release.XXXXXX")"
keychain="$work/release.keychain-db"
trap 'security delete-keychain "$keychain" 2>/dev/null || true; rm -rf "$work"' EXIT
printf '%s' "$p12" | base64 --decode >"$work/identity.p12"
printf '%s\n' "$private_key" >"$work/update-key"

tool="$unsigned/mmc-release"
# A downloaded artifact loses its modes.
chmod +x "$tool"
if ! public_half="$("$tool" public-key --key-file "$work/update-key")"; then
    echo "::error::mmc-release could not read the update key (UPDATE_KEY, the secret MMC_UPDATE_KEY)." >&2
    exit 1
fi
if [[ $public_half != "$PUBLIC_KEY" ]]; then
    echo "::error::The update key's public half is not PUBLIC_KEY (MMC_UPDATE_PUBLIC_KEY): apps would refuse it." >&2
    exit 1
fi

ditto -x -k "$unsigned/app.zip" "$work/app"
app="$work/app/Mac Media Center.app"
app_version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
if [[ $app_version != "$VERSION" ]]; then
    echo "::error::The app is version $app_version, not the release's $VERSION." >&2
    exit 1
fi
# Checked again once it is signed (scripts/package-release.sh), but first here, before the identity is imported. An app
# built before MMC_UPDATE_PUBLIC_KEY was set carries no key, and re-running only this job signs that same app again.
carried="$(plutil -extract MMCUpdatePublicKey raw "$app/Contents/Info.plist" 2>/dev/null || true)"
if [[ $carried != "$PUBLIC_KEY" ]]; then
    echo "::error::The app was built with another update key than PUBLIC_KEY (MMC_UPDATE_PUBLIC_KEY), or none:" \
        "\"$carried\". Re-run all jobs, or push again, so that it is built with MMC_UPDATE_PUBLIC_KEY." >&2
    exit 1
fi

sha1="$(MMC_P12_PASSWORD="$p12_password" MMC_KEYCHAIN_PASSWORD="$(openssl rand -hex 16)" \
    "$here/import-signing-identity.sh" "$keychain" "$work/identity.p12" | tail -1)"
if [[ ! $sha1 =~ ^[0-9A-Fa-f]{40}$ ]]; then
    echo "::error::The identity's certificate has no SHA-1: \"$sha1\"." >&2
    exit 1
fi
MMC_SIGNING_IDENTITY="$sha1" MMC_SIGNING_KEYCHAIN="$keychain" "$scripts/sign-app.sh" "$app"

# What macOS ties the app's permissions to, and what the updater checks a release against: the certificate the
# signature requires must be the identity's. An app signed by any other is not packaged.
if ! requirements="$(codesign --display --requirements - "$app")"; then
    echo "::error::codesign could not read the signed app's requirements." >&2
    exit 1
fi
requirement="$(printf '%s\n' "$requirements" | sed -n 's/^designated => //p')"
required="$(printf '%s\n' "$requirement" | sed -En 's/.*certificate (leaf|root) = H"([0-9A-Fa-f]{40})".*/\2/p' |
    tr '[:upper:]' '[:lower:]')"
if [[ $required != "$(printf '%s' "$sha1" | tr '[:upper:]' '[:lower:]')" ]]; then
    echo "::error::The app's designated requirement does not name the identity's certificate, $sha1: $requirement" >&2
    exit 1
fi

MMC_RELEASE_TOOL="$tool" "$scripts/package-release.sh" "$app" "$work/update-key" "$folder"
