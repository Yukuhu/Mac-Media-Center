#!/usr/bin/env bash
# Says whether a change touches anything that CI builds, tests or publishes. It reads the paths of the changed files,
# one per line, and prints "true" or "false" (docs/dev/ci-and-releases.md).
#
# Only what is listed here counts as documentation. Everything else is code, the workflow and these scripts included,
# and so is a change whose files are unknown: when in doubt, CI runs.
#
# Usage: git diff --name-only main... | scripts/code-changed.sh
set -euo pipefail

documentation='^(docs/.*|[^/]+\.md|LICENSE|\.github/ISSUE_TEMPLATE/.*|\.github/pull_request_template\.md)$'
# Documentation that tests read is code all the same: the protocol's fixtures, which the codec's tests decode.
read_by_tests='^docs/protocol/v1/fixtures/'

files="$(grep -v '^[[:space:]]*$' || true)"
if [[ -z "$files" ]] || grep -Evq "$documentation" <<<"$files" || grep -Eq "$read_by_tests" <<<"$files"; then
  echo true
else
  echo false
fi
