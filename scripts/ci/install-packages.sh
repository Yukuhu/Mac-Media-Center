#!/usr/bin/env bash
# Runs a command that installs Ubuntu packages with apt-get on a CI runner, once their files are there. A mirror of
# Ubuntu's archive can crawl: at 80 kB/s, the browsers' packages took up a job's whole 20 minutes. apt goes to the next
# mirror only when one fails or falls silent, so this limits how long the files may take, and tries once more with the
# runner's first mirror last. That try fetches only what has not arrived yet.
#
# The command runs twice, as root: first with apt told to download only, which may be stopped at any time, and then as
# it is, from the downloaded files and without a limit, because dpkg must not be stopped halfway.
#
# The files are fetched afresh on every run, not kept in a cache between runs: apt checks a file it downloads against
# the archive's signed checksums, but a file that is there already only by its size.
#
# Usage: scripts/ci/install-packages.sh <command> [<argument>...]
# Environment, optional:
#   FIRST_LIMIT, SECOND_LIMIT  how many seconds each try may take (default: 120 and 300; about 20 are usual)
#   RETRY_PAUSE                how many seconds to wait after a try that failed by itself (default: 15)
#   APT_MIRRORS                the runner image's list of mirrors (default: /etc/apt/apt-mirrors.txt)
# Exit status: 0 when the command succeeded; 1 when the files did not arrive in either try; 2 without a command; else
# the command's.
set -euo pipefail

if [[ $# -eq 0 ]]; then
    echo "usage: $0 <command> [<argument>...]" >&2
    exit 2
fi

mirrors="${APT_MIRRORS:-/etc/apt/apt-mirrors.txt}"
config="$(mktemp)"
trap 'rm -f "$config"' EXIT
echo 'APT::Get::Download-Only "true";' >"$config"

# Runs "$@", with variables before it if need be, as root, with this PATH: sudo's own lacks what setup-node installs.
as_root() {
    sudo env "PATH=$PATH" "$@"
}

# Fetches the files that "${@:2}" installs, for up to $1 seconds; false when they have not all arrived, with the reason
# in $reason.
fetch() {
    local limit=$1 status=0
    as_root APT_CONFIG="$config" timeout --kill-after=10 "$limit" "${@:2}" || status=$?
    case $status in
        0) return 0 ;;
        124 | 137)
            echo "::warning::The Ubuntu packages did not all arrive within $limit s."
            reason="The mirrors are slow: run the job again."
            ;;
        *)
            echo "::warning::The Ubuntu packages could not all be fetched (exit status $status)."
            reason="The log above says why."
            sleep "${RETRY_PAUSE:-15}"
            ;;
    esac
    return 1
}

if ! fetch "${FIRST_LIMIT:-120}" "$@"; then
    echo "Trying once more."
    # Last, not gone: apt still falls back to it. The order stays for whatever the job installs next. If that needs a
    # second try too, the first mirror becomes the first again: the image's other two are the same machines, Ubuntu's.
    if [[ -f $mirrors ]]; then
        sudo sed -i 's/\bpriority:1\b/priority:9/; t; s/\bpriority:9\b/priority:1/' "$mirrors"
        cat "$mirrors"
    fi
    if ! fetch "${SECOND_LIMIT:-300}" "$@"; then
        echo "::error::The Ubuntu packages did not arrive in two tries. $reason"
        exit 1
    fi
fi
as_root "$@"
