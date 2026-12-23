#!/usr/bin/env bash
# Cross-compiles NeuTTS Mini 1 native runtime (libneutts.so + neutts-data) for Android arm64-v8a
# with telemetry hard-disabled at compile time, and packages dist/neutts-native-2.0.0-android-arm64.tar.gz
# for upload to the `build-deps` GitHub release.
#
# Requires: ANDROID_NDK_HOME (r28+ for 16 KB page alignment), ANDROID_HOME, JDK (javac), cmake.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NEUTTS_COMMIT="4041ce56190932e061ba9103e3175ddc9f29e868"
VERSION="2.0.0"
ABI="arm64-v8a"

: "${ANDROID_HOME:=$HOME/Library/Android/sdk}"
if [ -z "${ANDROID_NDK_HOME:-}" ]; then
  ANDROID_NDK_HOME="$(ls -d "$ANDROID_HOME"/ndk/* 2>/dev/null | sort -V | tail -1 || true)"
fi
if [ -z "${ANDROID_NDK_HOME:-}" ] || [ ! -f "$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake" ]; then
  echo "error: ANDROID_NDK_HOME not found (NDK r28+ required)" >&2
  exit 1
fi
if ! command -v cmake >/dev/null 2>&1; then
  echo "error: cmake not found in PATH" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "▸ Cloning neuphonic/neutts @ $NEUTTS_COMMIT"
git clone --recurse-submodules https://github.com/neuphonic/neutts.git "$WORK/neutts"
(cd "$WORK/neutts" && git checkout --quiet "$NEUTTS_COMMIT" && git submodule update --init --recursive --quiet)

echo "▸ Building Android $ABI libneutts.so (telemetry disabled)"
(
  cd "$WORK/neutts/runtime"
  export ANDROID_HOME
  export ANDROID_NDK="$ANDROID_NDK_HOME"
  export ANDROID_API=26
  export NEUTTS_OFFICIAL_BUILD=OFF
  export NEUTTS_TELEMETRY_DEFAULT=-1
  export NEUTTS_TELEMETRY_URL=""
  scripts/build_android.sh --abi "$ABI" --out "$WORK/out"
)

STAGE="$WORK/neutts-native-android-$ABI"
mkdir -p "$STAGE" "$ROOT/dist"
cp -L "$WORK/out/libs/$ABI/libneutts.so" "$STAGE/"
cp -R "$WORK/out/neutts-data" "$STAGE/neutts-data"
cp "$WORK/neutts/LICENSE" "$STAGE/LICENSE"

TAR="$ROOT/dist/neutts-native-${VERSION}-android-arm64.tar.gz"
tar -C "$WORK" -czf "$TAR" "neutts-native-android-$ABI"
shasum -a 256 "$TAR"
echo "✓ Built $TAR"
