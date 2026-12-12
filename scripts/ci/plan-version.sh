#!/usr/bin/env bash
# Decides the version a CI run builds and whether it releases it, from the next version that
# TriPSs/conventional-changelog-action worked out from the commits (docs/dev/ci-and-releases.md). The action takes a
# breaking change to 1.0.0 even below 1.0; while the last release is 0.x, this raises the minor version instead.
#
# Usage: scripts/ci/plan-version.sh
# Environment:
#   SKIPPED              'false' when the action found releasable commits; anything else releases nothing
#   NEXT                 the action's next version, major.minor.patch
#   ON_MAIN              'true' on a push to main, which releases; anything else only says what merging would release
#   PREVIOUS_TAG         the last release's tag, empty for none: for the tests. Unset, it is read from the tags.
#   GITHUB_OUTPUT, GITHUB_STEP_SUMMARY  the files GitHub reads the step's outputs and summary from
# Writes previous, release, releasable and version to GITHUB_OUTPUT. Exit status: 0 when decided, 1 when NEXT or the
# last release is not major.minor.patch, 2 without the two files.
set -euo pipefail

if [[ -z ${GITHUB_OUTPUT:-} || -z ${GITHUB_STEP_SUMMARY:-} ]]; then
    echo "GITHUB_OUTPUT and GITHUB_STEP_SUMMARY are needed" >&2
    exit 2
fi

if [[ -n ${PREVIOUS_TAG+set} ]]; then
    previous="$PREVIOUS_TAG"
else
    previous=$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)
fi
current="${previous#v}"
echo "previous=$previous" >>"$GITHUB_OUTPUT"

if [[ ${SKIPPED:-} != false ]]; then
    echo "No releasable commits since ${previous:-the start}: nothing will be released." >>"$GITHUB_STEP_SUMMARY"
    { echo "release=false"; echo "releasable=false"; echo "version=${current:-0.0.0}"; } >>"$GITHUB_OUTPUT"
    exit 0
fi
next="${NEXT:-}"
if [[ ! $next =~ ^([0-9]{1,6})\.[0-9]{1,6}\.[0-9]{1,6}$ ]]; then
    echo "::error::The next version, \"$next\", is not major.minor.patch."
    exit 1
fi

# Below 1.0 a breaking change raises the minor version, as a feat does. Reaching 1.0 is a deliberate change to this
# script: while the last release is 0.x, nothing here gives 1.0.0.
version="$next"
if (( 10#${BASH_REMATCH[1]} > 0 )) && [[ ${current:-0.0.0} == 0.* ]]; then
    if [[ ! ${current:-0.0.0} =~ ^0\.([0-9]{1,6})\.[0-9]{1,6}$ ]]; then
        echo "::error::The last release, \"$previous\", is not major.minor.patch."
        exit 1
    fi
    version="0.$((10#${BASH_REMATCH[1]} + 1)).0"
    echo "Below 1.0 a breaking change raised the minor version: v$version, not v$next." | tee -a "$GITHUB_STEP_SUMMARY"
fi

echo "${previous:-nothing} -> v$version"
{ echo "releasable=true"; echo "version=$version"; } >>"$GITHUB_OUTPUT"
if [[ ${ON_MAIN:-} != true ]]; then
    echo "Merging this would release v$version (now ${previous:-no release})." >>"$GITHUB_STEP_SUMMARY"
    echo "release=false" >>"$GITHUB_OUTPUT"
    exit 0
fi
echo "Releasing v$version (was ${previous:-no release})." >>"$GITHUB_STEP_SUMMARY"
echo "release=true" >>"$GITHUB_OUTPUT"
