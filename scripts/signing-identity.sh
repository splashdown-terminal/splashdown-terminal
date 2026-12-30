#!/bin/bash
# Prints the identity a build of this checkout is signed with:
#   - CODESIGN_IDENTITY when that is set ("-" is ad-hoc),
#   - else the Developer ID of the project's team, when this Mac's keychain has it,
#   - else "-".
# Usage: scripts/signing-identity.sh [app that is to be replaced [its name: Splashdown or "Splashdown Dev"]]
#
# With an app named, it stops (exit 1) when an ad-hoc build would take the place of a copy whose
# background service is running with a Developer ID signature. That service trusts only apps of its own
# signer, so the new window would come up without its sessions. Naming CODESIGN_IDENTITY=- goes ahead anyway.
set -euo pipefail
TEAM=27S8VA45ZG
REPLACES="${1:-}"
NAME="${2:-Splashdown}"
STATE="$HOME/Library/Application Support/$NAME"
# In a session of Splashdown SPLASHDOWN_HOME is Splashdown's folder, which says nothing about Splashdown Dev's service.
if [ "$NAME" = Splashdown ]; then STATE="${SPLASHDOWN_HOME:-$STATE}"; fi

IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -nE "s/^ *[0-9]+\) ([0-9A-F]{40}) \"Developer ID Application: .*\($TEAM\)\"\$/\1/p" | head -n 1)" || true
  IDENTITY="${IDENTITY:--}"
fi

if [ "$IDENTITY" = - ] && [ -n "$REPLACES" ] && [ -d "$REPLACES" ]; then
  PID="$(cat "$STATE/daemon.pid" 2>/dev/null || true)"
  if [[ "$PID" =~ ^[0-9]+$ ]] && kill -0 "$PID" 2>/dev/null; then
    # The running program, not the file it was started from, which may have been replaced since.
    SIGNER="$(codesign -dv "$PID" 2>&1 | sed -n 's/^TeamIdentifier=//p' || true)"
    PROGRAM="$(lsof -a -p "$PID" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | head -n 1 || true)"
    FOLDER="$(cd "$REPLACES" && pwd -P)"
    if [ -n "$SIGNER" ] && [ "$SIGNER" != "not set" ] && [[ "$PROGRAM" == "$FOLDER"/* ]]; then
      if [ -z "${CODESIGN_IDENTITY:-}" ]; then
        cat >&2 <<TEXT
Stopped: the background service that runs from $REPLACES is signed by team $SIGNER,
and this Mac has no Developer ID certificate of team $TEAM to sign the new build with. An ad-hoc signed
build would not be let in to the running sessions. Nothing was changed.
Either install the certificate, or end the sessions ($NAME > Stop All Sessions and Quit) and run this again.
CODESIGN_IDENTITY=- goes ahead anyway.
TEXT
        exit 1
      fi
      echo "Note: the running service is signed by team $SIGNER and will not let this ad-hoc build in to its sessions." >&2
    fi
  fi
fi
echo "$IDENTITY"
