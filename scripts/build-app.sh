#!/bin/bash
# Builds LocalFlow.app (release) into build/ and installs it to ~/Applications.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
APP="$ROOT/build/LocalFlow.app"
INSTALL_DIR="$HOME/Applications"
KC="$HOME/Library/Keychains/localflow-signing.keychain-db"

echo "▸ Compiling (release)…"
swift build -c release --product LocalFlow 2>&1 | grep -Ev "^\[[0-9]+/[0-9]+\]" || true
BIN="$(swift build -c release --show-bin-path)/LocalFlow"
[ -x "$BIN" ] || { echo "Build failed"; exit 1; }

echo "▸ Bundling…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/LocalFlow"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# SwiftPM resource bundles (FluidAudio ships some), if any.
for b in "$(dirname "$BIN")"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done

echo "▸ Signing…"
"$ROOT/scripts/setup-signing.sh" || true
if security unlock-keychain -p localflow "$KC" 2>/dev/null &&
   codesign --force --deep --sign "LocalFlow Local Signing" --keychain "$KC" --identifier com.local.localflow "$APP" 2>/dev/null; then
  echo "  signed with local identity (permissions persist across rebuilds)"
else
  codesign --force --deep --sign - --identifier com.local.localflow "$APP"
  echo "  ad-hoc signed (re-grant Accessibility after each rebuild)"
fi

mkdir -p "$INSTALL_DIR"
rm -rf "$INSTALL_DIR/LocalFlow.app"
cp -R "$APP" "$INSTALL_DIR/LocalFlow.app"
echo "✓ Installed $INSTALL_DIR/LocalFlow.app"
