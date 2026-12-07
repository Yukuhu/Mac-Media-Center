#!/usr/bin/env bash
# Compares this repository's protocol v1 fixtures with the copy in a Home Control checkout. Both sides test against
# their own copy, so a fixture edited on one side only would let the two drift apart unnoticed.
#
# Usage: scripts/check-fixtures.sh <home-control-checkout>
# Exit status: 0 when the fixtures are identical, 1 when they differ, 2 when a directory is missing.
set -euo pipefail

if [[ $# -ne 1 ]]; then
    echo "usage: $0 <home-control-checkout>" >&2
    exit 2
fi

ours="$(cd "$(dirname "$0")/.." && pwd)/docs/protocol/v1/fixtures"
theirs="$1/protocols/src/testFixtures/resources/fixtures/mac/v1"

for dir in "$ours" "$theirs"; do
    if [[ ! -d $dir ]]; then
        echo "no fixtures at $dir" >&2
        exit 2
    fi
done

if ! diff -r "$ours" "$theirs"; then
    echo "fixtures differ" >&2
    exit 1
fi
echo "fixtures match: $theirs"
