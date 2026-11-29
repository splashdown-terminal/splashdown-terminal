#!/bin/bash
# Installs Splashdown into /Applications.
#   curl -fsSL https://raw.githubusercontent.com/splashdown-terminal/splashdown-terminal/main/install.sh | bash
# While the repository is private, run it from a clone, or use:  gh release download -R splashdown-terminal/splashdown-terminal
set -euo pipefail
REPO="splashdown-terminal/splashdown-terminal"
TMP="$(mktemp -d)"
MOUNT=""
cleanup() {
  if [ -n "$MOUNT" ]; then hdiutil detach "$MOUNT" >/dev/null 2>&1 || true; fi
  rm -rf "$TMP"
}
trap cleanup EXIT
fail() { echo "$*" >&2; exit 1; }

echo "Downloading the latest Splashdown…"
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  gh release download -R "$REPO" -p 'Splashdown-*.dmg' -p 'Splashdown-*.dmg.sha256' -D "$TMP"
else
  RELEASE="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest")" \
    || fail "No release found. Is the repository public yet?"
  URL="$(printf '%s\n' "$RELEASE" | sed -n 's/.*"browser_download_url": "\(.*\.dmg\)".*/\1/p' | head -1)"
  [ -n "$URL" ] || fail "No release found. Is the repository public yet?"
  SUM_URL="$(printf '%s\n' "$RELEASE" | sed -n 's/.*"browser_download_url": "\(.*\.dmg\.sha256\)".*/\1/p' | head -1)"
  [ -n "$SUM_URL" ] || fail "The release has no checksum file; not installing an unverified download."
  NAME="${URL##*/}"
  curl -fL --progress-bar -o "$TMP/$NAME" "$URL"
  curl -fsSL -o "$TMP/$NAME.sha256" "$SUM_URL"
fi

DMG="$(ls "$TMP"/*.dmg 2>/dev/null | head -1)"
[ -n "$DMG" ] || fail "The download did not contain a disk image."
SUM_FILE="$DMG.sha256"
[ -f "$SUM_FILE" ] || fail "The release has no checksum file for ${DMG##*/}; not installing an unverified download."
# Only the hash field: the file may name the image with or without a directory.
EXPECTED="$(awk 'NR == 1 { print $1 }' "$SUM_FILE")"
ACTUAL="$(shasum -a 256 "$DMG" | awk '{ print $1 }')"
[ -n "$EXPECTED" ] || fail "The checksum file for ${DMG##*/} is empty."
[ "$EXPECTED" = "$ACTUAL" ] || fail "Checksum mismatch for ${DMG##*/} (expected $EXPECTED, got $ACTUAL). Not installing."
echo "Checksum verified."

MOUNT="$(hdiutil attach -nobrowse -readonly "$DMG" | sed -n 's/.*\(\/Volumes\/.*\)/\1/p' | tail -1)"
[ -n "$MOUNT" ] && [ -d "$MOUNT/Splashdown.app" ] || fail "The disk image did not contain Splashdown.app."

# Copy beside the old app first, then swap, so a failed copy never leaves no app at all.
NEW=/Applications/.Splashdown.app.new
OLD=/Applications/.Splashdown.app.old
rm -rf "$NEW" "$OLD"
cp -R "$MOUNT/Splashdown.app" "$NEW" || { rm -rf "$NEW"; fail "Could not copy Splashdown into /Applications."; }
xattr -dr com.apple.quarantine "$NEW" 2>/dev/null || true
if [ -d /Applications/Splashdown.app ]; then
  echo "Replacing the existing /Applications/Splashdown.app (your sessions keep running in the background service)."
  mv /Applications/Splashdown.app "$OLD"
fi
if ! mv "$NEW" /Applications/Splashdown.app; then
  [ -d "$OLD" ] && mv "$OLD" /Applications/Splashdown.app
  rm -rf "$NEW"
  fail "Could not move the new Splashdown into place; the previous version was kept."
fi
rm -rf "$OLD"

mkdir -p "$HOME/.local/bin"
ln -sf /Applications/Splashdown.app/Contents/MacOS/splashdownctl "$HOME/.local/bin/splashdownctl"
case ":$PATH:" in
  *":$HOME/.local/bin:"*) ;;
  *) echo "Note: $HOME/.local/bin is not on your PATH, so splashdownctl will not be found by name. Add it in your shell profile." ;;
esac
# A background service that is already running moves to the new version without ending its sessions.
/Applications/Splashdown.app/Contents/MacOS/splashdownctl reload >/dev/null 2>&1 || true
echo "Installed. Open Splashdown from Applications, or run: open -a Splashdown"
