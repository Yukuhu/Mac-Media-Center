#!/usr/bin/env bash
# Makes the app's signing identity, once (docs/superpowers/specs/2026-12-09-updates-and-signing-design.md): a
# self-signed certificate for code signing and its private key, imported into a keychain where codesign finds them.
# macOS ties the app's permissions and Keychain access to this identity, so every release must be signed with it.
#
# Usage: scripts/make-signing-identity.sh [keychain]
#   keychain: the keychain to import into; the login keychain if left out.
# Environment:
#   MMC_IDENTITY_NAME      the certificate's name (default "Mac Media Center Signing")
#   MMC_KEYCHAIN_PASSWORD  the keychain's password, for a keychain made by a script (CI): lets codesign use the key
#                          without asking
#   MMC_SKIP_TRUST         set to leave the certificate untrusted, for a script that trusts it its own way (CI, as
#                          administrator): trusting it for this user asks for the password
#   MMC_P12_OUT            also write the identity, with its private key, to this new .p12 file, readable by its owner
#                          only: what CI's release secrets are made from (docs/dev/ci-and-releases.md)
#   MMC_P12_PASSWORD       that file's passphrase; needed with MMC_P12_OUT
# Exit status: 0 when the identity is made; 1 when one with that name exists already; 2 off a Mac.
set -euo pipefail

if [[ $(uname) != Darwin ]]; then
    echo "scripts/make-signing-identity.sh makes a macOS signing identity: run it on a Mac." >&2
    exit 2
fi

name="${MMC_IDENTITY_NAME:-Mac Media Center Signing}"
if [[ -n ${MMC_P12_OUT:-} ]]; then
    if [[ -z ${MMC_P12_PASSWORD:-} ]]; then
        echo "MMC_P12_OUT needs MMC_P12_PASSWORD, the .p12's passphrase" >&2
        exit 2
    fi
    if [[ -e $MMC_P12_OUT ]]; then
        echo "$MMC_P12_OUT exists already" >&2
        exit 2
    fi
fi
keychain="${1:-$(security default-keychain -d user | sed 's/^ *"//; s/"$//')}"

if security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
    echo "\"$name\" exists already in $keychain: releases must keep being signed with it." >&2
    exit 1
fi

# The private key never leaves this folder, which only its owner may read, until it is in the keychain.
umask 077
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# macOS's own LibreSSL: its PKCS#12 files are the kind `security import` reads.
openssl=/usr/bin/openssl
# A configuration rather than -addext, which not every LibreSSL knows.
cat >"$work/openssl.cnf" <<CONFIGURATION
[req]
distinguished_name = name
x509_extensions = codesigning
prompt = no
[name]
CN = $name
[codesigning]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CONFIGURATION
"$openssl" req -x509 -newkey rsa:3072 -sha256 -days 3650 -nodes -config "$work/openssl.cnf" \
    -keyout "$work/key.pem" -out "$work/certificate.pem" 2>/dev/null
password="${MMC_P12_PASSWORD:-$("$openssl" rand -hex 16)}"
"$openssl" pkcs12 -export -inkey "$work/key.pem" -in "$work/certificate.pem" -name "$name" \
    -out "$work/identity.p12" -passout "pass:$password"
security import "$work/identity.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null
if [[ -n ${MMC_P12_OUT:-} ]]; then
    # umask 077 above: only its owner may read it.
    cp "$work/identity.p12" "$MMC_P12_OUT"
    echo "wrote the identity to $MMC_P12_OUT"
fi
if [[ -n ${MMC_KEYCHAIN_PASSWORD:-} ]]; then
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$MMC_KEYCHAIN_PASSWORD" "$keychain" \
        >/dev/null
fi
# codesign signs only with an identity whose certificate macOS trusts for code signing, by name or by hash: trust
# this one for that, for this user. macOS asks for the password once.
if [[ -z ${MMC_SKIP_TRUST:-} ]]; then
    security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" "$work/certificate.pem"
fi

sha1="$("$openssl" x509 -in "$work/certificate.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"
echo "made \"$name\" in $keychain"
echo "its SHA-1, which builds sign with: $sha1"
echo "Back it up now: in Keychain Access, export \"$name\" with its private key as a .p12 with a passphrase,"
echo "and keep it offline. Without it, every household approves the app and its permissions once more."
