#!/bin/bash
# Prints the version the commit that is checked out would be released as. Used by the Release workflow
# and by scripts/release-local.sh, so both count the same way.
# Usage: scripts/release-version.sh [auto|patch|minor|major]
#
# The number comes from the newest v* tag:
#   - the patch number goes up by default            1.0.0 -> 1.0.1
#   - a commit message since then with a line that
#     is only "#minor"                               1.0.1 -> 1.1.0
#   - the same with "#major"                         1.1.0 -> 2.0.0
# A higher number written by hand in SplashdownVersion.current (SessionHost.swift) wins, and with no
# v* tag at all that number is the version.
#
# Exits 3, printing nothing on standard output, when the commit already is a release.
set -euo pipefail
cd "$(dirname "$0")/.."
BUMP="${1:-auto}"
VERSION_FILE=Sources/SplashdownDaemonKit/SessionHost.swift
case "$BUMP" in auto|patch|minor|major) ;; *) echo "usage: scripts/release-version.sh [auto|patch|minor|major]" >&2; exit 1 ;; esac

last="$(git tag --list 'v[0-9]*' --sort=-v:refname | head -n1)"
if [ -n "$last" ] && [ "$(git rev-list -n1 "$last")" = "$(git rev-parse HEAD)" ]; then
  echo "This commit is already released as $last." >&2
  exit 3
fi
written="$(sed -n 's/.*static let current = "\(.*\)".*/\1/p' "$VERSION_FILE")"
[[ "$written" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "SplashdownVersion.current ($written) is not a version number." >&2; exit 1; }
if [ -z "$last" ]; then
  next="$written"
else
  IFS=. read -r major minor patch <<<"${last#v}"
  if [ "$BUMP" = auto ]; then
    messages="$(git log "$last..HEAD" --format=%B)"
    if grep -qx '#major' <<<"$messages"; then BUMP=major
    elif grep -qx '#minor' <<<"$messages"; then BUMP=minor
    else BUMP=patch; fi
  fi
  case "$BUMP" in
    major) next="$((major + 1)).0.0" ;;
    minor) next="$major.$((minor + 1)).0" ;;
    *)     next="$major.$minor.$((patch + 1))" ;;
  esac
  next="$(printf '%s\n' "$next" "$written" | sort -V | tail -n1)"
fi
echo "Releasing $next (previous: ${last:-none})" >&2
echo "$next"
