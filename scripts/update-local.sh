#!/bin/bash
# Builds this checkout as "Splashdown Dev", installs it and (re)starts it. Splashdown Dev is an app of its own beside
# the released Splashdown: its own Dock icon (with a wrench), settings, sessions and background service.
# The released app and its sessions are never touched, so this is safe to run from a shell inside it.
#
# A Splashdown Dev that is running is replaced the way Splashdown → Update Splashdown does it: the window quits and
# opens again, its background service hands over to the new build, and its sessions keep running.
#
# Usage: scripts/update-local.sh [release|debug]
# Installs into /Applications/Splashdown Dev.app. SPLASHDOWN_APP="/path/to/Splashdown Dev.app" names another place.
# Nothing is downloaded, so nothing is checked against a release: any build of this checkout goes in.
# It is signed with the project's Developer ID when this Mac has it (see scripts/signing-identity.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="Splashdown Dev"
IDENTIFIER="io.github.splashdown-terminal.splashdown.dev"
BUILT="$(pwd -P)/dist/$NAME.app"
TARGET="${SPLASHDOWN_APP:-/Applications/$NAME.app}"
EXE="$TARGET/Contents/MacOS/Splashdown"
HOME_DIR="$HOME/Library/Application Support/$NAME"
# Run from inside Splashdown, these point at the live app's service and folder; nothing here has to do with it.
unset SPLASHDOWN_SOCKET SPLASHDOWN_SESSION_ID SPLASHDOWN_HOME

# Only ever Splashdown Dev, also when SPLASHDOWN_APP names the released app by mistake.
if [ -e "$TARGET" ]; then
  FOUND="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$TARGET/Contents/Info.plist" 2>/dev/null || true)"
  if [ "$FOUND" != "$IDENTIFIER" ]; then
    echo "$TARGET is not $NAME (${FOUND:-no identifier}). Nothing was built or replaced." >&2
    exit 1
  fi
fi
if [ "$TARGET" != "$BUILT" ] && [ ! -w "$(dirname "$TARGET")" ]; then
  echo "No permission to put an app in $(dirname "$TARGET"). SPLASHDOWN_APP names another place." >&2
  exit 1
fi

# Stops before anything is built or closed when the running service would not accept the new build.
scripts/signing-identity.sh "$TARGET" "$NAME" >/dev/null

# The copy being replaced only: never another copy, the released app or a test instance.
running() {
  for PID in $(pgrep -x Splashdown || true); do
    if lsof -a -p "$PID" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | grep -qxF "$EXE"; then echo "$PID"; fi
  done
}

# Noted before the build, which can replace the bundle the running app was started from.
PIDS="$(running)"
scripts/build-app.sh "${1:-release}" dev

# Staged beside the target so the swap is a rename on the same disk.
STAGED=""
if [ "$TARGET" != "$BUILT" ]; then
  STAGED="$(dirname "$TARGET")/.$NAME-update-$$.app"
  trap 'rm -rf "$STAGED"' EXIT
  ditto "$BUILT" "$STAGED"
fi

if [ -n "$PIDS" ]; then
  # Tells the new copy it was just updated: it says so, and restarts a service too old to hand over.
  [ -d "$HOME_DIR" ] && : > "$HOME_DIR/update-pending"
  for PID in $PIDS; do
    # An ordinary quit (as ⌘Q), not "Stop All Sessions and Quit".
    osascript -l JavaScript -e "ObjC.import('AppKit'); \$.NSRunningApplication.runningApplicationWithProcessIdentifier($PID).terminate" >/dev/null
  done
  STILL=""
  for _ in $(seq 1 100); do
    STILL=""
    for PID in $PIDS; do kill -0 "$PID" 2>/dev/null && STILL=1; done
    [ -z "$STILL" ] && break
    sleep 0.2
  done
  if [ -n "$STILL" ]; then
    rm -f "$HOME_DIR/update-pending"
    echo "$NAME did not quit within 20 seconds (is a dialog open?). Nothing was replaced; quit it and run this again." >&2
    exit 1
  fi
fi

if [ -n "$STAGED" ]; then
  OLD="$(dirname "$TARGET")/.$NAME-old-$$.app"
  [ -d "$TARGET" ] && mv "$TARGET" "$OLD"
  if ! mv "$STAGED" "$TARGET"; then
    [ -d "$OLD" ] && mv "$OLD" "$TARGET"
    rm -f "$HOME_DIR/update-pending"
    echo "Could not move the new build into place; the previous version was kept. Open $NAME again." >&2
    exit 1
  fi
  rm -rf "$OLD"
fi

# `open` hands the caller's environment on. From a session that includes its context's variables and secrets,
# which would then be in every session of Splashdown Dev; it starts as from the Dock instead.
env -i HOME="$HOME" "$(command -v open)" "$TARGET"
echo "$NAME $(sed -n 's/.*static let current = "\(.*\)".*/\1/p' Sources/SplashdownDaemonKit/SessionHost.swift) started from $TARGET"
