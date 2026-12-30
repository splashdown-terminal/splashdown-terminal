#!/bin/bash
# Writes dist/splashdown.rb, the Homebrew cask for the disk image in dist/, from packaging/splashdown.rb.
# Used by the Release workflow and by scripts/release-local.sh.
# Usage: scripts/write-cask.sh <version>
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: scripts/write-cask.sh <version>}"
sum="$(awk '{ print $1 }' "dist/Splashdown-$VERSION.dmg.sha256")"
sed -e "s/^  version .*/  version \"$VERSION\"/" \
    -e "s/^  sha256 .*/  sha256 \"$sum\"/" \
    packaging/splashdown.rb > dist/splashdown.rb
grep -qx "  version \"$VERSION\"" dist/splashdown.rb || { echo "cask version not set" >&2; exit 1; }
grep -qx "  sha256 \"$sum\"" dist/splashdown.rb || { echo "cask sha256 not set" >&2; exit 1; }
cat dist/splashdown.rb
