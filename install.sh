#!/bin/bash
# Installs Splashdown into /Applications.
#   curl -fsSL https://raw.githubusercontent.com/splashdown-terminal/splashdown-terminal/main/install.sh | bash
set -euo pipefail
REPO="splashdown-terminal/splashdown-terminal"
APPS=/Applications
# What every release is signed with: a Developer ID certificate issued by Apple to Splashdown's team.
# The app's own updater asks the same (Updater.releaseRequirement).
REQUIREMENT='anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "27S8VA45ZG"'
IDENTIFIER=io.github.splashdown-terminal.splashdown
TMP=""
MOUNT=""
cleanup() {
  if [ -n "$MOUNT" ]; then hdiutil detach "$MOUNT" >/dev/null 2>&1 || true; fi
  if [ -n "$TMP" ]; then rm -rf "$TMP"; fi
}
fail() { echo "$*" >&2; exit 1; }

version_of() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist" 2>/dev/null || true; }

# Puts the app at $1 into the folder $2. Copied beside the old app first, then swapped, so a failed
# copy never leaves no app at all. The signature is checked on that copy, the one that will be used;
# the published checksum comes from the same place as the download and does not say who made it.
place_app() {
  local new="$2/.Splashdown.app.new" old="$2/.Splashdown.app.old" app="$2/Splashdown.app"
  # An earlier run that was interrupted between the two moves left the only app there is under this name.
  if [ -d "$old" ] && [ ! -e "$app" ]; then mv "$old" "$app"; fi
  rm -rf "$new" "$old"
  # A link would be checked where it points and installed as a link.
  if [ -L "$1" ] || [ ! -d "$1" ]; then fail "The download is not an app. Not installing."; fi
  cp -R "$1" "$new" || { rm -rf "$new"; fail "Could not copy Splashdown into $2."; }
  if ! /usr/bin/codesign --verify --deep --strict -R="identifier \"$IDENTIFIER\" and $REQUIREMENT" "$new" 2>/dev/null; then
    rm -rf "$new"
    fail "The download is not signed by Splashdown's developer. Not installing."
  fi
  local have="" got
  got="$(version_of "$new")"
  if [ -d "$app" ]; then have="$(version_of "$app")"; fi
  if [ -n "$have" ] && [ "$have" != "$got" ] && [ "$(printf '%s\n' "$have" "$got" | sort -V | tail -n 1)" = "$have" ]; then
    rm -rf "$new"
    fail "The installed Splashdown $have is newer than the download ($got). Not installing. To go back anyway, remove $app first."
  fi
  if [ -d "$app" ]; then
    echo "Replacing the existing $app (your sessions keep running in the background service)."
    mv "$app" "$old"
  fi
  if ! mv "$new" "$app"; then
    [ -d "$old" ] && mv "$old" "$app"
    rm -rf "$new"
    fail "Could not move the new Splashdown into place; the previous version was kept."
  fi
  rm -rf "$old"
}

main() {
  trap cleanup EXIT
  TMP="$(mktemp -d)"
  echo "Downloading the latest Splashdown…"
  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    gh release download -R "$REPO" -p 'Splashdown-*.dmg' -p 'Splashdown-*.dmg.sha256' -D "$TMP"
  else
    RELEASE="$(curl -q -fsSL --proto '=https' --proto-redir '=https' "https://api.github.com/repos/$REPO/releases/latest")" \
      || fail "No release found. Is the repository public yet?"
    URL="$(printf '%s\n' "$RELEASE" | sed -n 's/.*"browser_download_url": "\(.*\.dmg\)".*/\1/p' | head -1)"
    [ -n "$URL" ] || fail "No release found. Is the repository public yet?"
    SUM_URL="$(printf '%s\n' "$RELEASE" | sed -n 's/.*"browser_download_url": "\(.*\.dmg\.sha256\)".*/\1/p' | head -1)"
    [ -n "$SUM_URL" ] || fail "The release has no checksum file; not installing an unverified download."
    NAME="${URL##*/}"
    curl -q -fL --proto '=https' --proto-redir '=https' --progress-bar -o "$TMP/$NAME" "$URL"
    curl -q -fsSL --proto '=https' --proto-redir '=https' -o "$TMP/$NAME.sha256" "$SUM_URL"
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

  place_app "$MOUNT/Splashdown.app" "$APPS"

  mkdir -p "$HOME/.local/bin"
  ln -sf /Applications/Splashdown.app/Contents/MacOS/splashdownctl "$HOME/.local/bin/splashdownctl"
  case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) echo "Note: $HOME/.local/bin is not on your PATH, so splashdownctl will not be found by name. Add it in your shell profile." ;;
  esac
  # A background service that is already running moves to the new version without ending its sessions.
  /Applications/Splashdown.app/Contents/MacOS/splashdownctl reload >/dev/null 2>&1 || true
  if pgrep -x Splashdown >/dev/null 2>&1; then
    echo "Installed. Quit Splashdown (Command-Q; your sessions keep running) and open it again to use the new version."
  else
    echo "Installed. Open Splashdown from Applications, or run: open -a Splashdown"
  fi
}

# Read to the end before anything runs, so a download cut short does nothing. Sourced (by the tests),
# it only defines the functions.
if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then main; fi
