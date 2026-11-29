#!/bin/bash
# Runs every test with coverage and prints line coverage per target.
# App code is measured too: the UI tests launch an instrumented app, which writes its own profile.
set -euo pipefail
cd "$(dirname "$0")/.."
PROFILES="$(mktemp -d /tmp/splashdown-cov.XXXXXX)"
export SPLASHDOWN_UI_PROFILE_DIR="$PROFILES"
BIN="$(swift build --show-bin-path)"
CODECOV_DIR="$BIN/codecov"
rm -rf "$CODECOV_DIR"
swift test --enable-code-coverage 2>&1 | grep -E "Test run with|✘" || true
MERGED="$PROFILES/merged.profdata"
find "$CODECOV_DIR" "$PROFILES" \( -name '*.profraw' -o -name '*.profdata' \) -print0 | xargs -0 xcrun llvm-profdata merge -sparse -o "$MERGED"
OBJECTS=("$BIN/Splashdown" -object "$BIN/splashdownctl")
for bundle in "$BIN"/*.xctest; do
  name="$(basename "$bundle" .xctest)"
  OBJECTS+=(-object "$bundle/Contents/MacOS/$name")
done
xcrun llvm-cov export -format=text -summary-only -instr-profile "$MERGED" "${OBJECTS[@]}" > "$PROFILES/summary.json"
python3 - "$PROFILES/summary.json" <<'PY'
import json, sys, collections
data = json.load(open(sys.argv[1]))
targets = collections.OrderedDict((t, [0, 0]) for t in ["SplashdownCore", "SplashdownDaemonKit", "SplashdownCLI", "SplashdownUI", "SplashdownApp"])
files = []
for f in data["data"][0]["files"]:
    name = f["filename"]
    if "/Sources/" not in name or "/.build/" in name:
        continue
    target = name.split("/Sources/")[1].split("/")[0]
    if target not in targets:
        continue
    lines = f["summary"]["lines"]
    targets[target][0] += lines["covered"]
    targets[target][1] += lines["count"]
    files.append((lines["percent"], lines["count"] - lines["covered"], name.split("/Sources/")[1]))
total_c = total_n = 0
print(f"{'Target':<20}{'Lines':>8}{'Covered':>9}{'Coverage':>10}")
for t, (c, n) in targets.items():
    if n:
        print(f"{t:<20}{n:>8}{c:>9}{100 * c / n:>9.2f}%")
        total_c += c; total_n += n
print(f"{'All':<20}{total_n:>8}{total_c:>9}{100 * total_c / total_n:>9.2f}%")
print("\nFiles with the most uncovered lines:")
for pct, missed, name in sorted(files, key=lambda x: -x[1])[:12]:
    print(f"  {missed:>5} lines  {pct:6.2f}%  {name}")
PY
echo "profiles: $PROFILES"
