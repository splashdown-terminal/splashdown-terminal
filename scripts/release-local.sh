#!/bin/bash
# Makes a release on this Mac, the same way the Release workflow does it on GitHub, for when GitHub's
# Mac runners do not come (jobs cancelled with "The job was not acquired by Runner of type hosted").
#
#   scripts/release-local.sh              tests, builds, signs, notarises, checks, asks, then publishes
#   scripts/release-local.sh --dry-run    all of that but publishing: nothing leaves this Mac but the notarisation
#   options: --bump auto|patch|minor|major (default auto), --commit REF (default origin/main), --yes (do not ask)
#
# Always the same way, whatever state this checkout is in: the commit is fetched from GitHub, must be on
# main, and is built from a fresh worktree of its own with no earlier build in it, using that commit's own
# scripts. Uncommitted changes here never get into a release. The files themselves are not byte for byte
# the same twice, since a signature and a notarisation ticket carry the time they were made.
#
# Needs, on this Mac:
#   - the Developer ID Application certificate of team 27S8VA45ZG in the keychain
#   - notarisation credentials: NOTARY_PROFILE (default "splashdown"), made once with
#       xcrun notarytool store-credentials splashdown --key <file.p8> --key-id <id> --issuer <issuer id>
#     or NOTARY_KEY, NOTARY_KEY_ID and NOTARY_ISSUER as scripts/notarize.sh describes
#   - the GitHub CLI signed in with write access to splashdown-terminal/splashdown-terminal and
#     splashdown-terminal/homebrew-tap (`gh auth login`)
#   - Swift 6.4, as on GitHub's xcode-27 runner
# The finished files are kept in dist/releases/v<version>/ of this checkout.
set -euo pipefail
# Found before the cd, so the lock below can start the script again from wherever it was called.
SELF="$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")"
# A key file named relative to where the script was called from, before the cd; the build runs elsewhere too.
if [ -n "${NOTARY_KEY:-}" ] && [[ "$NOTARY_KEY" != /* ]]; then NOTARY_KEY="$PWD/$NOTARY_KEY"; fi
cd "$(dirname "$0")/.."
ROOT="$(pwd -P)"
REPO=splashdown-terminal/splashdown-terminal
TEAM=27S8VA45ZG
SWIFT_WANTED=6.4
# A terminal inside Splashdown points at the running app; nothing here may reach it.
unset SPLASHDOWN_SOCKET SPLASHDOWN_SESSION_ID SPLASHDOWN_HOME

ARGS=("$@")
BUMP=auto REF=origin/main DRY=0 YES=0
while [ $# -gt 0 ]; do
  case "$1" in
    --bump) BUMP="${2:?--bump needs auto, patch, minor or major}"; shift 2 ;;
    --commit) REF="${2:?--commit needs a commit}"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    --yes) YES=1; shift ;;
    -h|--help) sed -n '2,22p' "$SELF" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option $1 (see --help)." >&2; exit 1 ;;
  esac
done
case "$BUMP" in auto|patch|minor|major) ;; *) echo "--bump is auto, patch, minor or major." >&2; exit 1 ;; esac

step() { printf '\n== %s\n' "$*"; }
fail() { echo "Stopped: $*" >&2; exit 1; }

# One release at a time on this Mac, as the workflow's concurrency group does on GitHub.
if [ -z "${SPLASHDOWN_RELEASE_LOCKED:-}" ]; then
  echo "(lockf reports \"already locked\" when another release is being made on this Mac)"
  SPLASHDOWN_RELEASE_LOCKED=1 exec /usr/bin/lockf -k -t 0 "/tmp/splashdown-release-$(id -u).lock" "$SELF" ${ARGS[@]+"${ARGS[@]}"}
fi

step "What this Mac has"
swift_version="$(swift --version 2>&1 | sed -nE 's/.*Swift version ([0-9]+\.[0-9]+).*/\1/p' | head -n1)"
[ "$swift_version" = "$SWIFT_WANTED" ] || fail "Swift is ${swift_version:-missing}, the releases are built with $SWIFT_WANTED."
echo "Swift $swift_version ($(xcode-select -p))"
security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application: .*($TEAM)" \
  || fail "no Developer ID Application certificate of team $TEAM in the keychain."
echo "Has the Developer ID of team $TEAM"
NOTARY_ENV=()
if [ -n "${NOTARY_KEY:-}" ]; then
  : "${NOTARY_KEY_ID:?NOTARY_KEY is set but NOTARY_KEY_ID is not}"
  [ -r "$NOTARY_KEY" ] || fail "NOTARY_KEY ($NOTARY_KEY) cannot be read."
  # Empty counts as unset in scripts/notarize.sh, so a NOTARY_PROFILE in this shell cannot win over the key.
  NOTARY_ENV=(NOTARY_KEY="$NOTARY_KEY" NOTARY_KEY_ID="$NOTARY_KEY_ID" NOTARY_ISSUER="${NOTARY_ISSUER:-}" NOTARY_PROFILE=)
  check=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID"); [ -z "${NOTARY_ISSUER:-}" ] || check+=(--issuer "$NOTARY_ISSUER")
  WHICH="the key in NOTARY_KEY"
else
  PROFILE="${NOTARY_PROFILE:-splashdown}"
  NOTARY_ENV=(NOTARY_PROFILE="$PROFILE" NOTARY_KEY=)
  check=(--keychain-profile "$PROFILE")
  WHICH="keychain profile \"$PROFILE\""
fi
# Asked now, not after a ten-minute build.
xcrun notarytool history "${check[@]}" >/dev/null 2>&1 \
  || fail "Apple's notary service does not accept the credentials ($WHICH). See --help."
echo "Apple's notary service accepts the credentials"
if [ $DRY = 0 ]; then
  permission="$(gh repo view "$REPO" --json viewerPermission -q .viewerPermission)" \
    || fail "the GitHub CLI cannot reach $REPO (signed in? \`gh auth status\`)."
  case "$permission" in
    ADMIN|MAINTAIN|WRITE) ;;
    *) fail "the GitHub CLI's account has ${permission:-no} access to $REPO; publishing needs WRITE." ;;
  esac
  echo "GitHub CLI signed in as $(gh api user -q .login), $permission on $REPO"
fi

step "The commit"
git fetch --quiet --tags --force origin
SHA="$(git rev-parse --verify "$REF^{commit}")" || fail "$REF is not a commit."
git merge-base --is-ancestor "$SHA" origin/main || fail "$REF ($SHA) is not on main at GitHub."
# Never an older commit under a newer number: installed copies would "update" to older code.
latest="$(git tag --list 'v[0-9]*' --sort=-v:refname | head -n1)"
if [ -n "$latest" ]; then
  git merge-base --is-ancestor "$latest" "$SHA" || fail "$REF is older than the latest release, $latest."
fi
git log -1 --format='%h %s' "$SHA"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/splashdown-release.XXXXXX")"
SRC="$WORK/src"
cleanup() {
  git -C "$ROOT" worktree remove --force "$SRC" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT
git worktree add --quiet --detach "$SRC" "$SHA"
cd "$SRC"
for script in release-version.sh check-release.sh write-cask.sh update-tap.sh make-dmg.sh; do
  [ -x "scripts/$script" ] || fail "${SHA:0:7} has no scripts/$script: it is older than releases made on a Mac."
done
IDENTITY="$(CODESIGN_IDENTITY= scripts/signing-identity.sh)"
[ "$IDENTITY" != - ] || fail "the commit's scripts/signing-identity.sh finds no Developer ID in the keychain."

step "The version"
code=0
VERSION="$(scripts/release-version.sh "$BUMP")" || code=$?
[ $code -ne 3 ] || { echo "Nothing to do."; exit 0; }
[ $code -eq 0 ] || fail "the version could not be worked out."
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "\"$VERSION\" is not a version number."
# Only "not found" lets it go on; any other answer from GitHub stops it here rather than after the build.
answer="$(gh api "repos/$REPO/releases/tags/v$VERSION" --jq .tag_name 2>&1)" && fail "v$VERSION is already a release on GitHub."
[[ "$answer" == *"HTTP 404"* ]] || fail "could not ask GitHub whether v$VERSION exists: $answer"
sed -i '' "s/static let current = \".*\"/static let current = \"$VERSION\"/" Sources/SplashdownDaemonKit/SessionHost.swift
grep -q "static let current = \"$VERSION\"" Sources/SplashdownDaemonKit/SessionHost.swift || fail "the version could not be written into the source."

step "Tests (as the workflow runs them)"
LOG="$WORK/test.log"
# The workflow gives the tests 8 minutes; here a wait for another session's test run (the lock in
# scripts/test.sh) comes on top. A hanging test must not hold the release and every other session's tests.
LIMIT="${SPLASHDOWN_RELEASE_TEST_LIMIT:-900}"
set -m # its own process group, so all of it can be stopped
scripts/test.sh --filter "SplashdownCoreTests|UpdaterTests" > "$LOG" 2>&1 &
pid=$!
set +m
for _ in $(seq 1 "$LIMIT"); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
if kill -0 "$pid" 2>/dev/null; then
  echo "The tests were still running after $LIMIT s; stopped. Started but not finished:" >&2
  comm -23 <(sed -nE 's/.*Test (.*) started.*/\1/p' "$LOG" | sort -u) \
           <(sed -nE 's/.*Test (.*) (passed|failed) after.*/\1/p' "$LOG" | sort -u) >&2 || true
  kill -TERM -- "-$pid" 2>/dev/null || true
  sleep 2
  kill -KILL -- "-$pid" 2>/dev/null || true
fi
code=0; wait "$pid" || code=$?
grep -E "Test run with|✘" "$LOG" | sed -E $'s/\x1b\\[[0-9;]*m//g' | head -30 || true
# A filter that matches nothing passes too.
for part in theRequirementIsOneCodesignReadsAndTheInstallerAsksTheSame aProgramInTheSettingsWaitsForTheUser; do
  grep -q "Test $part.* passed" "$LOG" || { echo "$part did not pass, or did not run." >&2; code=1; }
done
if [ $code -ne 0 ]; then
  mkdir -p "$ROOT/dist"; cp "$LOG" "$ROOT/dist/release-test.log"
  fail "the tests did not pass; the output is in dist/release-test.log."
fi

step "Build, sign and notarise (several minutes)"
env CODESIGN_IDENTITY="$IDENTITY" "${NOTARY_ENV[@]}" scripts/make-dmg.sh

step "Check what was built"
scripts/check-release.sh "$VERSION"

step "The Homebrew cask"
scripts/write-cask.sh "$VERSION" >/dev/null
OUT="$ROOT/dist/releases/v$VERSION"
rm -rf "$OUT"; mkdir -p "$OUT"
cp "dist/Splashdown-$VERSION.dmg" "dist/Splashdown-$VERSION.dmg.sha256" dist/splashdown.rb "$OUT/"
echo "Kept in $OUT"

if [ $DRY = 1 ]; then
  step "Dry run: v$VERSION was built and checked, nothing was published"
  exit 0
fi
if [ $YES = 0 ]; then
  printf '\nPublish Splashdown %s from %s on GitHub and in the Homebrew tap? [y/N] ' "$VERSION" "${SHA:0:7}"
  read -r answer || answer=""
  [[ "$answer" =~ ^[yYjJ] ]] || { echo "Not published. The files are in $OUT."; exit 0; }
fi

step "Publish the release"
gh release create "v$VERSION" --repo "$REPO" \
  "dist/Splashdown-$VERSION.dmg" "dist/Splashdown-$VERSION.dmg.sha256" dist/splashdown.rb \
  --target "$SHA" --title "Splashdown $VERSION" --generate-notes

step "Update the Homebrew tap"
GITHUB_REPOSITORY="$REPO" scripts/update-tap.sh "$VERSION" || fail "v$VERSION is published, but the tap was not updated.
Try again with the commit's own script:
  git worktree add --detach /tmp/splashdown-tap $SHA && cd /tmp/splashdown-tap && mkdir -p dist \\
    && cp \"$OUT/splashdown.rb\" dist/ && scripts/update-tap.sh $VERSION"

step "Splashdown $VERSION is out: https://github.com/$REPO/releases/tag/v$VERSION"
