#!/usr/bin/env bash
# Packs a verified NeuTTS Mini 1 download folder (from upstream runtime/scripts/get_models.sh)
# plus the 22 built-in voice .mtv files into Yuyue's modular distribution archives for
# GitHub Releases (`models-1`) and ModelScope (`nowtin/yuyue-models`).
#
# Usage:
#   scripts/pack-neutts-models.sh <neutts-models-dir> <neutts-repo-voices-dir> [out-dir]
#
# Prerequisites:
#   1. Accept terms at https://huggingface.co/neuphonic/neutts-mini-1 and run `hf auth login`
#   2. Run upstream `runtime/scripts/get_models.sh --cloning --japanese <neutts-models-dir>`
#   3. Pass `<neutts-repo>/neutts/voices` as the second argument.
set -euo pipefail

MODELS_DIR="$(cd "${1:?missing <neutts-models-dir> (from runtime/scripts/get_models.sh)}" && pwd)"
VOICES_DIR="$(cd "${2:?missing <neutts-repo-voices-dir> (neutts/voices)}" && pwd)"
RAW_OUT_DIR="${3:-$(cd "$(dirname "$0")/.." && pwd)/dist/neutts-models}"
mkdir -p "$RAW_OUT_DIR"
OUT_DIR="$(cd "$RAW_OUT_DIR" && pwd)"

require_file() {
  [ -f "$1" ] || { echo "error: missing required file: $1" >&2; exit 1; }
}

require_file "$MODELS_DIR/neutts-backbone-q8_0.gguf"
require_file "$MODELS_DIR/neutts-decoder-q8_0.gguf"
require_file "$VOICES_DIR/voices.json"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 1. Base CPU pack (~75 MB): backbone + decoder + 22 voices + license notices
BASE_STAGE="$WORK/neutts-mini-1"
mkdir -p "$BASE_STAGE/voices"
cp "$MODELS_DIR/neutts-backbone-q8_0.gguf" "$BASE_STAGE/"
cp "$MODELS_DIR/neutts-decoder-q8_0.gguf" "$BASE_STAGE/"
cp "$VOICES_DIR"/*.mtv "$BASE_STAGE/voices/"
cp "$VOICES_DIR/voices.json" "$BASE_STAGE/voices/"
for notice in LICENSE THIRD_PARTY_NOTICES.md SHA256SUMS; do
  [ -f "$MODELS_DIR/$notice" ] && cp "$MODELS_DIR/$notice" "$BASE_STAGE/"
done
rm -f "$OUT_DIR/neutts-mini-1-base.zip"
(cd "$BASE_STAGE" && zip -qry "$OUT_DIR/neutts-mini-1-base.zip" .)

# 2. Optional Voice Encoder (~47 MB, Apache-2.0)
if [ -f "$MODELS_DIR/neutts-voice-encoder-q8_0.gguf" ]; then
  cp "$MODELS_DIR/neutts-voice-encoder-q8_0.gguf" "$OUT_DIR/"
fi

# 3. Optional Apple Neural Engine Core ML models (~120 MB)
ANE_DIRS="$(find "$MODELS_DIR" -maxdepth 1 -type d -name '*.mlmodelc' | sort || true)"
if [ -n "$ANE_DIRS" ]; then
  ANE_STAGE="$WORK/ane"
  mkdir -p "$ANE_STAGE"
  while IFS= read -r d; do
    [ -n "$d" ] && cp -R "$d" "$ANE_STAGE/"
  done <<< "$ANE_DIRS"
  rm -f "$OUT_DIR/neutts-mini-1-ane.zip"
  (cd "$ANE_STAGE" && zip -qry "$OUT_DIR/neutts-mini-1-ane.zip" .)
fi

# 4. Optional Japanese dictionary (~107 MB, BSD-3-Clause)
if [ -d "$MODELS_DIR/japanese" ]; then
  rm -f "$OUT_DIR/neutts-mini-1-ja.zip"
  (cd "$MODELS_DIR" && zip -qry "$OUT_DIR/neutts-mini-1-ja.zip" japanese)
fi

echo "=== Packed NeuTTS Mini 1 bundles ($OUT_DIR) ==="
for f in "$OUT_DIR"/*; do
  [ -f "$f" ] || continue
  bytes=$(stat -f%z "$f" 2>/dev/null || stat -c%s "$f")
  sha=$(shasum -a 256 "$f" | awk '{print $1}')
  printf "%-36s %12s bytes  sha256:%s\n" "$(basename "$f")" "$bytes" "$sha"
done
