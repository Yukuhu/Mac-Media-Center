#!/usr/bin/env bash
# Starts the official Jellyfin server on loopback, with one user and a library of one short clip, for the tests that
# sign in and play against a real server (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md,
# docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md). The build is pinned by its checksum. It prints the
# environment those tests read, one NAME=value line each, for $GITHUB_ENV:
#   JELLYFIN_TEST_URL, JELLYFIN_TEST_USER, JELLYFIN_TEST_PASSWORD (made for this run), JELLYFIN_TEST_ITEM (the clip),
#   JELLYFIN_TEST_PID
#
# Usage: scripts/ci/jellyfin-test-server.sh <folder>
#   folder  where the server and its data go; made if missing
# Needs ffmpeg on the PATH, without which Jellyfin does not start.
# Environment, optional:
#   JELLYFIN_ARCHIVE_DIR  where the downloaded build is kept between runs (default: the folder)
# Exit status: 0 when the server answers and its user exists; anything else when a step fails.
set -euo pipefail

if [[ $# -ne 1 ]]; then
    echo "usage: $0 <folder>" >&2
    exit 2
fi

version=12.4
url="https://repo.jellyfin.org/files/server/linux/stable/v$version/amd64/jellyfin_$version-amd64.tar.xz"
sha256=29831bfda5699018d1d3058085c6b837fb31da34b5eab3c98259aa12da80375f
port=8096
server="http://127.0.0.1:$port"

# Jellyfin refuses to start without it.
if ! command -v ffmpeg >/dev/null; then
    echo "Jellyfin needs ffmpeg on the PATH: install it first (on Ubuntu: apt-get install ffmpeg)" >&2
    exit 1
fi

folder="$1"
mkdir -p "$folder"/{data,cache,config,log}
archive_dir="${JELLYFIN_ARCHIVE_DIR:-$folder}"
mkdir -p "$archive_dir"
archive="$archive_dir/jellyfin_$version-amd64.tar.xz"
if [[ ! -f $archive ]] || ! echo "$sha256  $archive" | sha256sum --check --quiet >/dev/null 2>&1; then
    echo "downloading Jellyfin $version" >&2
    curl --fail --silent --show-error --location --retry 3 --output "$archive" "$url"
fi
echo "$sha256  $archive" | sha256sum --check --quiet
tar --extract --xz --file "$archive" --directory "$folder"

# Loopback only, without discovery or UPnP: nothing outside this machine reaches it.
cat >"$folder/config/network.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<NetworkConfiguration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
  <InternalHttpPort>$port</InternalHttpPort>
  <PublicHttpPort>$port</PublicHttpPort>
  <EnableHttps>false</EnableHttps>
  <AutoDiscovery>false</AutoDiscovery>
  <EnableUPnP>false</EnableUPnP>
  <EnableIPv6>false</EnableIPv6>
  <EnableRemoteAccess>false</EnableRemoteAccess>
  <LocalNetworkAddresses>
    <string>127.0.0.1</string>
  </LocalNetworkAddresses>
</NetworkConfiguration>
XML

if curl --silent --max-time 2 --output /dev/null "$server/System/Info/Public"; then
    echo "something already answers at $server" >&2
    exit 1
fi
nohup "$folder/jellyfin/jellyfin" --datadir "$folder/data" --cachedir "$folder/cache" --configdir "$folder/config" \
    --logdir "$folder/log" --webdir "$folder/jellyfin/jellyfin-web" >"$folder/server.log" 2>&1 &
pid=$!

user=household
password="$(openssl rand -hex 12)"
auth='MediaBrowser Client="MMC tests", Device="CI", DeviceId="mmc-tests-setup", Version="0.0.1"'
# The server answers its public information while it still migrates its database, and 503 to the startup wizard
# until it is done: ready means the wizard answers.
ready() {
    curl --fail --silent --max-time 2 "$server/Startup/Configuration" -H "Authorization: $auth" >/dev/null 2>&1
}
for _ in $(seq 1 240); do
    ready && break
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    sleep 0.5
done
if ! ready; then
    echo "Jellyfin did not start:" >&2
    tail -n 40 "$folder/server.log" >&2
    exit 1
fi

startup() {
    curl --fail --silent --show-error --max-time 10 -X "$1" "$server/Startup/$2" -H "Authorization: $auth" \
        -H 'Content-Type: application/json' ${3:+--data "$3"} >/dev/null
}
startup POST Configuration '{"UICulture":"en-US","MetadataCountryCode":"US","PreferredMetadataLanguage":"en"}'
# Reading the first user makes it; then it gets its name and password.
startup GET User
startup POST User "{\"Name\":\"$user\",\"Password\":\"$password\"}"
startup POST Complete

# The clip: 20 seconds of VP9 and Opus, which jellyfin-web plays directly, in a Movies library.
movies="$folder/media/movies"
mkdir -p "$movies/Test Clip (2024)"
ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc2=size=320x180:rate=25 \
    -f lavfi -i sine=frequency=440:sample_rate=48000 -t 20 -c:v libvpx-vp9 -b:v 200k -deadline realtime \
    -cpu-used 8 -c:a libopus -b:a 48k "$movies/Test Clip (2024)/Test Clip (2024).webm"
token="$(curl --fail --silent --show-error --max-time 10 -X POST "$server/Users/AuthenticateByName" \
    -H "Authorization: $auth" -H 'Content-Type: application/json' \
    --data "{\"Username\":\"$user\",\"Pw\":\"$password\"}" | grep -o '"AccessToken":"[0-9a-f]*"' | cut -d'"' -f4)"
signed_in="$auth, Token=\"$token\""
curl --fail --silent --show-error --max-time 10 -X POST -G "$server/Library/VirtualFolders" \
    -H "Authorization: $signed_in" --data-urlencode name=Movies --data-urlencode collectionType=movies \
    --data-urlencode refreshLibrary=true --data-urlencode "paths=$movies" >/dev/null
item=
for _ in $(seq 1 120); do
    item="$(curl --fail --silent --max-time 5 -G "$server/Items" -H "Authorization: $signed_in" \
        --data-urlencode Recursive=true --data-urlencode IncludeItemTypes=Movie |
        grep -o '"Id":"[0-9a-f]*"' | head -n 1 | cut -d'"' -f4)" || item=
    [[ -n $item ]] && break
    sleep 0.5
done
if [[ -z $item ]]; then
    echo "Jellyfin did not find the clip:" >&2
    tail -n 40 "$folder/server.log" >&2
    exit 1
fi
echo "Jellyfin $version answers at $server, with the user $user and one clip" >&2

echo "JELLYFIN_TEST_URL=$server"
echo "JELLYFIN_TEST_USER=$user"
echo "JELLYFIN_TEST_PASSWORD=$password"
echo "JELLYFIN_TEST_ITEM=$item"
echo "JELLYFIN_TEST_PID=$pid"
