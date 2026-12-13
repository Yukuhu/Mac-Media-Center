#!/usr/bin/env bash
# Decides the version a CI run builds and whether it releases it, from the next version that
# TriPSs/conventional-changelog-action worked out from the commits (docs/dev/ci-and-releases.md). The action takes a
# breaking change to 1.0.0 even below 1.0; while the last release is 0.x, this raises the minor version instead.
#
# Usage: scripts/ci/plan-version.sh
# Environment:
#   SKIPPED              'false' when the action found releasable commits; anything else releases nothing
#   NEXT                 the action's next version, major.minor.patch
#   OLD_VERSION          the version the action counted from, empty for none: it must be the last release's
#   ON_MAIN              'true' on a push to main, which releases; anything else only says what merging would release
#   PREVIOUS_TAG         the last release's tag, empty for none: for the tests. Unset, it is read from the tags.
#   GITHUB_OUTPUT, GITHUB_STEP_SUMMARY  the files GitHub reads the step's outputs and summary from
# Writes previous, release, releasable and version to GITHUB_OUTPUT. Exit status: 0 when decided; 1 when the last
# release is not major.minor.patch or not the one the action counted from, when NEXT is not major.minor.patch or does
# not follow the last release, or when the version is a tag already; 2 without the two files.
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

# The last release is the version a run without releasable commits builds, and the one the next version raises: v and
# major.minor.patch, without leading zeros, as the action reads versions.
if [[ -n $previous ]]; then
    if [[ $previous != v* || ! $current =~ ^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$ ]]; then
        echo "::error::The last release, \"$previous\", is not major.minor.patch."
        exit 1
    fi
    major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}" patch="${BASH_REMATCH[3]}"
fi
# The action finds the last release its own way, in git log's output: it skips tags that are not versions, and takes a
# commit message that reads like a tag for one. Counted from anything else, its next version could be released already.
if [[ ${OLD_VERSION:-} != "$current" ]]; then
    counted="${OLD_VERSION:+v$OLD_VERSION}"
    echo "::error::The action counted the commits since ${counted:-the start}, but the last release is" \
        "${previous:-none yet}: a tag the action skips, or a commit message that reads like git log's tags, misled it."
    exit 1
fi

if [[ ${SKIPPED:-} != false ]]; then
    echo "No releasable commits since ${previous:-the start}: nothing will be released." >>"$GITHUB_STEP_SUMMARY"
    { echo "release=false"; echo "releasable=false"; echo "version=${current:-0.0.0}"; } >>"$GITHUB_OUTPUT"
    exit 0
fi
next="${NEXT:-}"
if [[ ! $next =~ ^[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}$ ]]; then
    echo "::error::The next version, \"$next\", is not major.minor.patch."
    exit 1
fi
# The action raises the last release's major, minor or patch version, and gives 0.1.0 when there is none.
if [[ -n $previous ]]; then
    successors=("$major.$minor.$((patch + 1))" "$major.$((minor + 1)).0" "$((major + 1)).0.0")
else
    successors=(0.1.0)
fi
if [[ " ${successors[*]} " != *" $next "* ]]; then
    echo "::error::The next version, $next, does not follow the last release, ${previous:-none yet}: it can only be" \
        "${successors[*]}."
    exit 1
fi

# Below 1.0 a breaking change raises the minor version, as a feat does. Reaching 1.0 is a deliberate change to this
# script: while the last release is 0.x, nothing here gives 1.0.0.
version="$next"
if [[ -n $previous && $major == 0 && $next == 1.0.0 ]]; then
    version="0.$((minor + 1)).0"
fi

# The release job tags v<version> once the app is signed, which fails if the tag exists already: on a commit outside
# this one's history, neither git describe nor the action sees it. On a pull request it can be a release main made
# after the run's merge commit: a new push makes a new merge commit.
taken="$(git tag --list "v$version")"
if [[ -n $taken ]]; then
    echo "::error::v$version is a tag already, so the release job could not make it: delete that tag, or, if main" \
        "released it after this run's merge commit was made, push again."
    exit 1
fi

if [[ $version != "$next" ]]; then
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
