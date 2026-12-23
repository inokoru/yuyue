#!/usr/bin/env bash
# Embeds prebuilt NeuTTS.framework (from build-deps GitHub Release or apple/NeuTTS/NeuTTS.xcframework)
# into a built macOS Yuyue.app bundle and ad-hoc signs it — zero local cmake/brew required.
#
# Usage: scripts/embed-neutts-macos.sh [path/to/Yuyue.app]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/apple/build/dd/Build/Products/Debug/Yuyue.app}"
XC="$ROOT/apple/NeuTTS/NeuTTS.xcframework"
URL="https://github.com/inokoru/yuyue/releases/download/build-deps/NeuTTS-2.0.0.xcframework.zip"
SHA="2d27d41073cc1607e4cddc2ab6698f3df081142a29509e44ad5871abfb488e23"

if [ ! -d "$APP" ]; then
  echo "error: app bundle not found at $APP (build macOS Debug first)" >&2
  exit 1
fi

if [ ! -d "$XC" ]; then
  echo "▸ Fetching NeuTTS-2.0.0.xcframework.zip from build-deps..."
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  curl -fL --retry 3 -o "$TMP/neutts.zip" "$URL"
  echo "$SHA  $TMP/neutts.zip" | shasum -a 256 -c -
  mkdir -p "$ROOT/apple/NeuTTS"
  unzip -q "$TMP/neutts.zip" "NeuTTS.xcframework/*" -d "$ROOT/apple/NeuTTS"
fi

SLICE="$(find "$XC" -maxdepth 2 -type d -path '*/macos*/NeuTTS.framework' | head -n 1 || true)"
if [ -z "$SLICE" ]; then
  echo "error: macOS NeuTTS.framework slice not found inside $XC" >&2
  exit 1
fi

DEST="$APP/Contents/Frameworks/NeuTTS.framework"
mkdir -p "$APP/Contents/Frameworks"
rm -rf "$DEST"
cp -R "$SLICE" "$DEST"
codesign --force --sign - "$DEST"
codesign --force --sign - "$APP"
echo "✓ Embedded NeuTTS.framework into $APP"
