#!/bin/bash
# Builds a release app and wraps it in dist/Splashdown-<version>.dmg (drag to Applications).
# With CODESIGN_IDENTITY set to a Developer ID, the app and the image are signed; with NOTARY_KEY or NOTARY_PROFILE set
# as well (see scripts/notarize.sh), both are notarised and carry their ticket.
set -euo pipefail
cd "$(dirname "$0")/.."
NOTARISE="${NOTARY_KEY:-${NOTARY_PROFILE:-}}"
if [ -n "$NOTARISE" ] && [ "${CODESIGN_IDENTITY:--}" = - ]; then
  echo "NOTARY_KEY or NOTARY_PROFILE is set but CODESIGN_IDENTITY is not: only a Developer ID signature can be notarised." >&2
  exit 1
fi
# Named outright, so a release is never signed by whatever identity this Mac happens to have.
export CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
scripts/build-app.sh release
# The app gets a ticket of its own: it is copied out of the image, which leaves the image's behind.
if [ -n "$NOTARISE" ]; then scripts/notarize.sh dist/Splashdown.app; fi
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' dist/Splashdown.app/Contents/Info.plist)"
STAGE="$(mktemp -d)"
cp -R dist/Splashdown.app "$STAGE/Splashdown.app"
ln -s /Applications "$STAGE/Applications"
DMG="dist/Splashdown-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Splashdown $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
if [ "$CODESIGN_IDENTITY" != - ]; then codesign --force --timestamp --sign "$CODESIGN_IDENTITY" "$DMG"; fi
if [ -n "$NOTARISE" ]; then scripts/notarize.sh "$DMG"; fi
# Last, because signing and stapling change the image.
# A bare file name, so `shasum -c` works next to the downloaded image.
(cd dist && shasum -a 256 "Splashdown-$VERSION.dmg" | tee "Splashdown-$VERSION.dmg.sha256")
