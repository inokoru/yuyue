#!/usr/bin/env bash
# Builds NeuTTS Mini 1 native runtime (NeuTTS.xcframework for macOS arm64, iOS arm64, iOS Simulator arm64)
# with telemetry hard-disabled at compile time, and packages dist/NeuTTS-2.0.0.xcframework.zip
# for upload to the `build-deps` GitHub release.
#
# Usage: scripts/build-neutts-apple.sh [--install] [--slices "macos ios ios-sim"]
# Requires: Xcode, cmake (brew install cmake), optional ninja (brew install ninja).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NEUTTS_COMMIT="4041ce56190932e061ba9103e3175ddc9f29e868"
VERSION="2.0.0"
SLICES="macos ios ios-sim"
INSTALL=0

while (($#)); do
  case "$1" in
    --install) INSTALL=1; shift ;;
    --slices) SLICES="$2"; shift 2 ;;
    -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

if ! command -v cmake >/dev/null 2>&1; then
  echo "error: cmake not found in PATH (install via: brew install cmake ninja)" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "▸ Cloning neuphonic/neutts @ $NEUTTS_COMMIT"
git clone --recurse-submodules https://github.com/neuphonic/neutts.git "$WORK/neutts"
(cd "$WORK/neutts" && git checkout --quiet "$NEUTTS_COMMIT" && git submodule update --init --recursive --quiet)

echo "▸ Building NeuTTS.xcframework ($SLICES, telemetry disabled)"
(
  cd "$WORK/neutts/runtime"
  export NEUTTS_OFFICIAL_BUILD=OFF
  export NEUTTS_TELEMETRY_DEFAULT=-1
  export NEUTTS_TELEMETRY_URL=""
  scripts/build_apple.sh --slices "$SLICES" --out "$WORK/out"
)

OUT_DIR="$ROOT/dist"
mkdir -p "$OUT_DIR"
ZIP="$OUT_DIR/NeuTTS-${VERSION}.xcframework.zip"
rm -f "$ZIP"
(cd "$WORK/out" && zip -qry "$ZIP" NeuTTS.xcframework)
shasum -a 256 "$ZIP"

if [ "$INSTALL" -eq 1 ]; then
  mkdir -p "$ROOT/apple/NeuTTS"
  rm -rf "$ROOT/apple/NeuTTS/NeuTTS.xcframework"
  cp -R "$WORK/out/NeuTTS.xcframework" "$ROOT/apple/NeuTTS/NeuTTS.xcframework"
  echo "✓ Installed $ROOT/apple/NeuTTS/NeuTTS.xcframework"
fi
echo "✓ Built $ZIP"
