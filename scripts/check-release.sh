#!/bin/bash
# Checks what scripts/make-dmg.sh built before it is published: signed as install.sh and the app's updater
# demand, notarised with the ticket attached, the right version, universal, built for SDK 14.0, and the
# checksum file matches. Used by the Release workflow and by scripts/release-local.sh.
# Usage: scripts/check-release.sh <version>
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: scripts/check-release.sh <version>}"
app=dist/Splashdown.app
codesign --verify --deep --strict "$app"
eval "$(grep '^REQUIREMENT=' install.sh)"
eval "$(grep '^IDENTIFIER=' install.sh)"
codesign --verify -R="identifier \"$IDENTIFIER\" and $REQUIREMENT" "$app"
for item in "$app" "dist/Splashdown-$VERSION.dmg"; do
  codesign --verify -R="$REQUIREMENT" "$item"
  xcrun stapler validate "$item"
done
built="$("$app/Contents/MacOS/splashdownctl" version)"
[ "$built" = "$VERSION" ] || { echo "splashdownctl reports $built, expected $VERSION" >&2; exit 1; }
for program in Splashdown splashdownctl; do
  sdk="$(xcrun vtool -show-build "$app/Contents/MacOS/$program" | awk '$1 == "sdk" { print $2 }' | sort -u)"
  # One line per architecture in a universal program; they must agree.
  echo "$program: built for SDK $sdk"
  [ "$sdk" = "14.0" ] || { echo "expected SDK 14.0" >&2; exit 1; }
  archs="$(lipo -archs "$app/Contents/MacOS/$program")"
  echo "$program: $archs"
  for want in arm64 x86_64; do
    grep -qw "$want" <<<"$archs" || { echo "$program lacks $want" >&2; exit 1; }
  done
done
(cd dist && shasum -a 256 -c "Splashdown-$VERSION.dmg.sha256")
