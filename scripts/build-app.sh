#!/bin/bash
# Builds dist/Splashdown.app from the Swift package. Usage: scripts/build-app.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
VERSION="$(sed -n 's/.*static let current = "\(.*\)".*/\1/p' Sources/SplashdownDaemonKit/SessionHost.swift)"
[ -n "$VERSION" ] || { echo "Could not read SplashdownVersion.current from Sources/SplashdownDaemonKit/SessionHost.swift" >&2; exit 1; }
# Release builds are universal (Apple silicon and Intel); debug builds only the machine's own
# architecture, which is quicker. UNIVERSAL=0 or 1 overrides that.
UNIVERSAL="${UNIVERSAL:-$([ "$CONFIG" = release ] && echo 1 || echo 0)}"
ARCH_FLAGS=()
if [ "$UNIVERSAL" = 1 ]; then ARCH_FLAGS=(--arch arm64 --arch x86_64); fi
swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --product Splashdown
swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --product splashdownctl
BIN="$(swift build -c "$CONFIG" ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"
APP="dist/Splashdown.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Splashdown" "$APP/Contents/MacOS/Splashdown"
cp "$BIN/splashdownctl" "$APP/Contents/MacOS/splashdownctl"
# Record the oldest supported macOS as the SDK the programs were built with. macOS picks
# how windows and controls look and behave from that number, and toolchains disagree on
# what to write there (Swift 6.4 writes 14.0, 6.3 the SDK it compiled with), so without
# this a release built elsewhere would not look like the app that was tested here.
MIN_MACOS="14.0"
for PROGRAM in Splashdown splashdownctl; do
  xcrun vtool -set-build-version macos "$MIN_MACOS" "$MIN_MACOS" -replace \
    -output "$APP/Contents/MacOS/$PROGRAM" "$APP/Contents/MacOS/$PROGRAM" >/dev/null
  if [ "$UNIVERSAL" = 1 ]; then
    ARCHS="$(lipo -archs "$APP/Contents/MacOS/$PROGRAM")"
    for WANT in arm64 x86_64; do
      case " $ARCHS " in *" $WANT "*) ;; *) echo "$PROGRAM is not universal (has: $ARCHS)" >&2; exit 1 ;; esac
    done
  fi
done
if [ -f Resources/Splashdown.icns ]; then cp Resources/Splashdown.icns "$APP/Contents/Resources/Splashdown.icns"; fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Splashdown</string>
  <key>CFBundleDisplayName</key><string>Splashdown</string>
  <key>CFBundleIdentifier</key><string>io.github.splashdown-terminal.splashdown</string>
  <key>CFBundleExecutable</key><string>Splashdown</string>
  <key>CFBundleIconFile</key><string>Splashdown</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>${MIN_MACOS}</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
  <key>NSHumanReadableCopyright</key><string>© 2026 Splashdown</string>
  <key>NSAppleEventsUsageDescription</key><string>Programs you run in Splashdown may ask to control other apps.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Programs you run in Splashdown may read files in your Desktop folder.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Programs you run in Splashdown may read files in your Documents folder.</string>
  <key>NSMicrophoneUsageDescription</key><string>Splashdown listens while you dictate, and programs you run in Splashdown may use the microphone.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Splashdown turns what you dictate into text for a session or a saved prompt.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Programs you run in Splashdown may read files in your Downloads folder.</string>
</dict>
</plist>
PLIST
# Hardened runtime: another program cannot load code into Splashdown (DYLD_INSERT_LIBRARIES) and so
# borrow what macOS has allowed it (microphone, Keychain, the folders granted to the terminal).
# The service checks the app's signature before it trusts it with everything.
ENTITLEMENTS=packaging/Splashdown.entitlements
SIGN=(--force --options runtime --entitlements "$ENTITLEMENTS" --sign "${CODESIGN_IDENTITY:--}")
# Notarisation needs Apple's timestamp; an ad-hoc signature cannot have one.
if [ "${CODESIGN_IDENTITY:--}" != - ]; then SIGN+=(--timestamp); fi
codesign "${SIGN[@]}" "$APP/Contents/MacOS/splashdownctl" >/dev/null
codesign "${SIGN[@]}" "$APP" >/dev/null
echo "$APP ($VERSION, $CONFIG)"
