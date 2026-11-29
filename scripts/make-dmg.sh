#!/bin/bash
# Builds a release app and wraps it in dist/Splashdown-<version>.dmg (drag to Applications).
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build-app.sh release
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' dist/Splashdown.app/Contents/Info.plist)"
STAGE="$(mktemp -d)"
cp -R dist/Splashdown.app "$STAGE/Splashdown.app"
ln -s /Applications "$STAGE/Applications"
DMG="dist/Splashdown-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Splashdown $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
# A bare file name, so `shasum -c` works next to the downloaded image.
(cd dist && shasum -a 256 "Splashdown-$VERSION.dmg" | tee "Splashdown-$VERSION.dmg.sha256")
