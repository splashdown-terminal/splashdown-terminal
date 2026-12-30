#!/bin/bash
# Sends a signed app or disk image to Apple's notary service, waits for the answer and staples the
# ticket, so macOS can check it without a network. Usage: scripts/notarize.sh <path to .app or .dmg>
#
# Needs an App Store Connect API key in the environment:
#   NOTARY_KEY      path to the .p8 file
#   NOTARY_KEY_ID   the key's id
#   NOTARY_ISSUER   the issuer id (team keys; leave empty for an individual key)
# or, on a Mac of one's own, NOTARY_PROFILE: the name of credentials kept in the keychain with
# `xcrun notarytool store-credentials`, so no key file has to lie around.
set -euo pipefail
TARGET="${1:?usage: scripts/notarize.sh <path to .app or .dmg>}"
if [ -n "${NOTARY_PROFILE:-}" ]; then
  AUTH=(--keychain-profile "$NOTARY_PROFILE")
else
  : "${NOTARY_KEY:?NOTARY_KEY (or NOTARY_PROFILE) is not set}" "${NOTARY_KEY_ID:?NOTARY_KEY_ID is not set}"
  AUTH=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID")
  if [ -n "${NOTARY_ISSUER:-}" ]; then AUTH+=(--issuer "$NOTARY_ISSUER"); fi
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
UPLOAD="$TARGET"
if [ -d "$TARGET" ]; then # the notary service takes files, not folders
  UPLOAD="$WORK/$(basename "$TARGET").zip"
  ditto -c -k --keepParent "$TARGET" "$UPLOAD"
fi

echo "Notarising $(basename "$TARGET")…"
RESULT="$WORK/result.plist"
CODE=0
xcrun notarytool submit "$UPLOAD" "${AUTH[@]}" --wait --timeout 20m --output-format plist > "$RESULT" || CODE=$?
# The status decides, not the exit code: a rejected upload is still a completed request.
STATUS="$(/usr/libexec/PlistBuddy -c 'Print :status' "$RESULT" 2>/dev/null || true)"
if [ "$STATUS" != Accepted ]; then
  echo "Notarisation did not succeed (status: ${STATUS:-none}, exit code $CODE)." >&2
  cat "$RESULT" >&2
  ID="$(/usr/libexec/PlistBuddy -c 'Print :id' "$RESULT" 2>/dev/null || true)"
  if [ -n "$ID" ]; then xcrun notarytool log "$ID" "${AUTH[@]}" >&2 || true; fi
  exit 1
fi
xcrun stapler staple "$TARGET"
xcrun stapler validate "$TARGET"
