#!/bin/bash
# Builds Splashdown from this checkout, installs it and restarts it the way Splashdown → Update Splashdown
# does: the window quits and opens again, the background service hands over to the new build, and
# every session keeps running. Safe to run from a shell inside Splashdown.
#
# Usage: scripts/update-local.sh [release|debug]
# Installs into /Applications/Splashdown.app when that exists, otherwise runs dist/Splashdown.app.
# SPLASHDOWN_APP=/path/to/Splashdown.app picks another copy to replace.
# Nothing is downloaded, so nothing is checked against a release: any build of this checkout goes in.
# It is signed with the project's Developer ID when this Mac has it (see scripts/signing-identity.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
BUILT="$(pwd -P)/dist/Splashdown.app"
if [ -n "${SPLASHDOWN_APP:-}" ]; then TARGET="$SPLASHDOWN_APP"
elif [ -d /Applications/Splashdown.app ]; then TARGET=/Applications/Splashdown.app
else TARGET="$BUILT"; fi
EXE="$TARGET/Contents/MacOS/Splashdown"
HOME_DIR="${SPLASHDOWN_HOME:-$HOME/Library/Application Support/Splashdown}"
# Run from inside Splashdown, these point at the live service; nothing here should talk to it directly.
unset SPLASHDOWN_SOCKET SPLASHDOWN_SESSION_ID

# Stops before anything is built or closed when the running service would not accept the new build.
scripts/signing-identity.sh "$TARGET" >/dev/null

# The copy being replaced only: never another copy or a test instance.
running() {
  for PID in $(pgrep -x Splashdown || true); do
    if lsof -a -p "$PID" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | grep -qxF "$EXE"; then echo "$PID"; fi
  done
}

# Noted before the build, which can replace the bundle the running app was started from.
PIDS="$(running)"
scripts/build-app.sh "${1:-release}"

# Staged beside the target so the swap is a rename on the same disk.
STAGED=""
if [ "$TARGET" != "$BUILT" ]; then
  [ -w "$(dirname "$TARGET")" ] || { echo "No permission to replace $TARGET" >&2; exit 1; }
  STAGED="$(dirname "$TARGET")/.Splashdown-update-$$.app"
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
    echo "Splashdown did not quit within 20 seconds (is a dialog open?). Nothing was replaced; quit it and run this again." >&2
    exit 1
  fi
fi

if [ -n "$STAGED" ]; then
  OLD="$(dirname "$TARGET")/.Splashdown-old-$$.app"
  [ -d "$TARGET" ] && mv "$TARGET" "$OLD"
  if ! mv "$STAGED" "$TARGET"; then
    [ -d "$OLD" ] && mv "$OLD" "$TARGET"
    rm -f "$HOME_DIR/update-pending"
    echo "Could not move the new build into place; the previous version was kept. Open Splashdown again." >&2
    exit 1
  fi
  rm -rf "$OLD"
fi

open "$TARGET"
echo "Splashdown $(sed -n 's/.*static let current = "\(.*\)".*/\1/p' Sources/SplashdownDaemonKit/SessionHost.swift) started from $TARGET"
