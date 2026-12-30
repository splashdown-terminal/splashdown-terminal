#!/bin/bash
# Puts dist/splashdown.rb into the Homebrew tap (splashdown-terminal/homebrew-tap, a public repository of
# its own) once the release's disk image can be downloaded without signing in, as Homebrew does it.
# Used by the Release workflow and by scripts/release-local.sh.
# Usage: scripts/update-tap.sh <version>
#
# TAP_REMOTE is the address to clone and push. The workflow gives an ssh address and a deploy key in
# GIT_SSH_COMMAND; on a Mac the default is https with the credentials of the GitHub CLI (`gh auth login`).
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: scripts/update-tap.sh <version>}"
REPO="${GITHUB_REPOSITORY:-splashdown-terminal/splashdown-terminal}"
REMOTE="${TAP_REMOTE:-https://github.com/splashdown-terminal/homebrew-tap.git}"
# A private repository's downloads answer 404 without a token: the tap would point at nothing.
curl -fsSIL --retry 5 --retry-all-errors -o /dev/null \
  "https://github.com/$REPO/releases/download/v$VERSION/Splashdown-$VERSION.dmg" \
  || { echo "${GITHUB_ACTIONS:+::error::}The disk image cannot be downloaded publicly; the tap was not changed." >&2; exit 1; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
GIT=(git)
# Only for https: lets git ask the GitHub CLI for the token instead of a credential helper set up by hand.
if [[ "$REMOTE" == https://* ]]; then GIT=(git -c credential.helper= -c 'credential.helper=!gh auth git-credential'); fi
"${GIT[@]}" clone --quiet --depth 1 "$REMOTE" "$WORK/tap"
mkdir -p "$WORK/tap/Casks"
install -m 644 dist/splashdown.rb "$WORK/tap/Casks/splashdown.rb"
cd "$WORK/tap"
git add Casks/splashdown.rb
if git diff --cached --quiet; then echo "The tap already has $VERSION."; exit 0; fi
git -c user.name=Splashdown -c user.email=362369225+bifrost-terminal@users.noreply.github.com commit --quiet -m "Splashdown $VERSION"
"${GIT[@]}" push --quiet
echo "The tap now has Splashdown $VERSION."
