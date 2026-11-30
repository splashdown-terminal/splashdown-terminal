#!/bin/bash
# Runs every test, the three test bundles side by side. `swift test` runs them one after another,
# which takes about twice as long. With arguments (a filter, say) it is plain `swift test`.
set -uo pipefail
cd "$(dirname "$0")/.."
SELF="$(pwd -P)/scripts/test.sh"
# A terminal inside Splashdown points at the running app; tests must never reach it.
unset SPLASHDOWN_SOCKET SPLASHDOWN_SESSION_ID
# One test run at a time on this Mac, across every checkout and worktree: two at once starve each
# other's app instances of CPU and fail with timeouts that have nothing to do with the change.
# The lock goes when its holder ends, however it ends. SPLASHDOWN_TEST_NO_LOCK=1 skips it.
if [ -z "${SPLASHDOWN_TEST_LOCKED:-}" ] && [ -z "${SPLASHDOWN_TEST_NO_LOCK:-}" ] && [ -x /usr/bin/lockf ]; then
  LOCK="/tmp/splashdown-test-$(id -u).lock"
  if ! /usr/bin/lockf -k -s -t 0 "$LOCK" true 2>/dev/null; then
    echo "Another Splashdown test run is going on (another session or worktree); waiting for it to finish…" >&2
  fi
  SPLASHDOWN_TEST_LOCKED=1 exec /usr/bin/lockf -k "$LOCK" "$SELF" "$@"
fi
if [ $# -gt 0 ]; then exec swift test "$@"; fi

swift build --build-tests 2>&1 | grep -E "error|warning: unre|Compiling|Build complete" | tail -5
[ "${PIPESTATUS[0]}" -eq 0 ] || { echo "The build failed."; exit 1; }

BIN="$(swift build --show-bin-path)"
HELPER="$(dirname "$(xcrun -f swift-test)")/../libexec/swift/pm/swiftpm-testing-helper"
DEVELOPER="$(xcode-select -p)/Platforms/MacOSX.platform/Developer"
shopt -s nullglob
BUNDLES=("$BIN"/*.xctest)
# The helper is what `swift test` itself starts for each bundle. Without it, fall back.
if [ ! -x "$HELPER" ] || [ ${#BUNDLES[@]} -eq 0 ]; then exec swift test; fi

LOGS="$(mktemp -d "${TMPDIR:-/tmp}/splashdown-test.XXXXXX")"
PIDS=()
NAMES=()
for bundle in "${BUNDLES[@]}"; do
  name="$(basename "$bundle" .xctest)"
  binary="$bundle/Contents/MacOS/$name"
  DYLD_FRAMEWORK_PATH="$DEVELOPER/Library/Frameworks" DYLD_LIBRARY_PATH="$DEVELOPER/usr/lib" \
    "$HELPER" --test-bundle-path "$binary" --parallel "$binary" --testing-library swift-testing \
    > "$LOGS/$name.log" 2>&1 &
  PIDS+=($!)
  NAMES+=("$name")
done

failed=0
for i in "${!PIDS[@]}"; do
  name="${NAMES[$i]}"
  wait "${PIDS[$i]}"
  code=$?
  summary="$(grep -E "Test run with" "$LOGS/$name.log" | tail -1 | sed -E $'s/\x1b\\[[0-9;]*m//g')"
  if [ $code -ne 0 ] || [ -z "$summary" ]; then
    failed=1
    grep -E "✘" "$LOGS/$name.log" | sed -E $'s/\x1b\\[[0-9;]*m//g'
    [ -n "$summary" ] || echo "✘ $name ended without a result (exit $code); see $LOGS/$name.log"
  fi
  [ -z "$summary" ] || echo "$name: ${summary#* }"
done
if [ -n "${SPLASHDOWN_TEST_KEEP_LOGS:-}" ]; then echo "Logs: $LOGS"; elif [ $failed -eq 0 ]; then rm -rf "$LOGS"; else echo "Full output: $LOGS"; fi
exit $failed
