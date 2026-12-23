#!/bin/sh
# 把本机离线模型同步到 GitHub Releases（models-1）和 / 或魔搭 ModelScope（国内高速镜像）。
# 三端按需下载后均会核对 BLAKE3，对不上就不用；支持 HTTP Range 断点续传。
#
# 用法：
#   scripts/upload-models.sh <模型文件夹> [选项]
#
# 选项：
#   --repo <owner/repo>          GitHub 仓库（默认 inokoru/yuyue）
#   --modelscope [owner/repo]    同步到魔搭公开模型仓（默认 nowtin/yuyue-models）
#   --only-modelscope            只传魔搭，跳过 GitHub Releases
#   --fonts <字体文件夹>          顺带把 fonts/*.ttf|*.otf 传到魔搭的 fonts/ 目录（加速霞鹜文楷/思源字体）
#
# 兼容旧用法：scripts/upload-models.sh <模型文件夹> <GitHub 仓库>
#
# 魔搭首次使用：
#   1. 在 https://modelscope.cn 创建公开模型仓（如 nowtin/yuyue-models）
#   2. pip install -U modelscope && modelscope login --token <你的访问令牌>（也支持 uvx --from modelscope）
#   3. 运行：scripts/upload-models.sh models --modelscope nowtin/yuyue-models
set -eu

DIR=""
REPO="inokoru/yuyue"
MS_REPO=""
ONLY_MS=0
FONTS_DIR=""

while [ $# -gt 0 ]; do
  case "$1" in
    --repo)
      REPO="${2:?--repo 需要仓库名}"
      shift 2
      ;;
    --modelscope)
      if [ $# -ge 2 ] && [ "${2#--}" = "$2" ]; then
        MS_REPO="$2"
        shift 2
      else
        MS_REPO="nowtin/yuyue-models"
        shift
      fi
      ;;
    --only-modelscope)
      ONLY_MS=1
      [ -n "$MS_REPO" ] || MS_REPO="nowtin/yuyue-models"
      shift
      ;;
    --fonts)
      FONTS_DIR="${2:?--fonts 需要字体文件夹}"
      shift 2
      ;;
    -h|--help)
      sed -n '2,20p' "$0"
      exit 0
      ;;
    *)
      if [ -z "$DIR" ]; then
        DIR="$1"
      else
        REPO="$1"
      fi
      shift
      ;;
  esac
done

: "${DIR:?要给模型所在文件夹（用法见 --help）}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
YUYUE=$ROOT/core/target/release/yuyue

check() { # 文件 应有的 BLAKE3 或 sha256:<hex>（和 App 里写的一致）
  case "$2" in
    sha256:*)
      want="${2#sha256:}"
      if command -v shasum >/dev/null 2>&1; then
        got=$(shasum -a 256 "$1" | awk '{print $1}')
      else
        got=$(sha256sum "$1" | awk '{print $1}')
      fi
      [ "$got" = "$want" ] || { echo "$1 的 SHA-256 是 ${got}，App 要的是 ${want}，不传" >&2; exit 1; }
      ;;
    *)
      got=$("$YUYUE" digest "$1")
      [ "$got" = "$2" ] || { echo "$1 的 BLAKE3 是 ${got}，App 要的是 $2，不传" >&2; exit 1; }
      ;;
  esac
}
FILES=""
NAMES=""
maybe_add() { # 文件 应有的 BLAKE3
  [ -f "$1" ] || return 0
  check "$1" "$2"
  FILES="$FILES $1"
  NAMES="$NAMES $(basename "$1")"
}
# 跨端轻量旁白模型（Kokoro-82M-v1.1-zh Int8，Apache-2.0）。
KOKORO=$ROOT/apple/Yuyue/Speech/KokoroVoice.swift
if [ -f "$KOKORO" ]; then
  KOKORO_DIGEST=$(sed -n 's/.*static let bundleDigest = "\(.*\)".*/\1/p' "$KOKORO")
  [ -n "$KOKORO_DIGEST" ] && maybe_add "$DIR/kokoro-v1_1-1.zip" "$KOKORO_DIGEST"
fi
# 跨端离线高精度转写模型（Cohere Transcribe 2.0 Nano / Full Q4_K_M，Apache-2.0）、
# Silero 神经 VAD（MIT）与 NVIDIA Sortformer 4 说话人分离模型（NVIDIA Open Model License）。
COHERE=$ROOT/apple/Yuyue/Speech/CohereListener.swift
if [ -f "$COHERE" ]; then
  COHERE_NANO_DIGEST=$(sed -n 's/.*case \.nano: "\([0-9a-f]\{64\}\)".*/\1/p' "$COHERE" | head -n 1)
  COHERE_FULL_DIGEST=$(sed -n 's/.*case \.full: "\(sha256:[0-9a-f]\{64\}\)".*/\1/p' "$COHERE" | head -n 1)
  SILERO_VAD_DIGEST=$(sed -n 's/.*static let vadDigest = "\(sha256:[0-9a-f]\{64\}\)".*/\1/p' "$COHERE" | head -n 1)
  SORTFORMER_DIGEST=$(sed -n 's/.*static let diarizeDigest = "\(sha256:[0-9a-f]\{64\}\)".*/\1/p' "$COHERE" | head -n 1)
  [ -n "$COHERE_NANO_DIGEST" ] && maybe_add "$DIR/cohere-transcribe-2.0-nano-Q4_K_M.gguf" "$COHERE_NANO_DIGEST"
  [ -n "$COHERE_FULL_DIGEST" ] && maybe_add "$DIR/cohere-transcribe-2.0-Q4_K_M.gguf" "$COHERE_FULL_DIGEST"
  [ -n "$SILERO_VAD_DIGEST" ] && maybe_add "$DIR/silero-vad-v6.2-F32.gguf" "$SILERO_VAD_DIGEST"
  [ -n "$SORTFORMER_DIGEST" ] && maybe_add "$DIR/diar_streaming_sortformer_4spk-v2.1-Q8_0.gguf" "$SORTFORMER_DIGEST"
fi
# 跨端 9 语超轻量离线旁白与本地克隆模型（NeuTTS Mini 1，NeuTTS Open License v1.1）。
NEUTTS=$ROOT/apple/Yuyue/Speech/NeuTtsModel.swift
if [ -f "$NEUTTS" ]; then
  maybe_add_optional_digest() {
    [ -f "$1" ] || return 0
    if [ -n "$2" ]; then
      check "$1" "$2"
    fi
    FILES="$FILES $1"
    NAMES="$NAMES $(basename "$1")"
  }
  NEUTTS_BASE_DIGEST=$(sed -n 's/.*static let baseBundleDigest = "\(.*\)".*/\1/p' "$NEUTTS" | head -n 1)
  NEUTTS_ENC_DIGEST=$(sed -n 's/.*static let encoderDigest = "\(.*\)".*/\1/p' "$NEUTTS" | head -n 1)
  NEUTTS_ANE_DIGEST=$(sed -n 's/.*static let aneBundleDigest = "\(.*\)".*/\1/p' "$NEUTTS" | head -n 1)
  NEUTTS_JA_DIGEST=$(sed -n 's/.*static let jaBundleDigest = "\(.*\)".*/\1/p' "$NEUTTS" | head -n 1)
  maybe_add_optional_digest "$DIR/neutts-mini-1-base.zip" "$NEUTTS_BASE_DIGEST"
  maybe_add_optional_digest "$DIR/neutts-voice-encoder-q8_0.gguf" "$NEUTTS_ENC_DIGEST"
  maybe_add_optional_digest "$DIR/neutts-mini-1-ane.zip" "$NEUTTS_ANE_DIGEST"
  maybe_add_optional_digest "$DIR/neutts-mini-1-ja.zip" "$NEUTTS_JA_DIGEST"
fi
[ -n "$FILES" ] || { echo "$DIR 里没有待上传的模型文件" >&2; exit 1; }

if [ "$ONLY_MS" -eq 0 ]; then
  [ "$(gh repo view "$REPO" --json visibility -q .visibility)" = PUBLIC ] || { echo "$REPO 不是公开仓库，别人下载会是 404" >&2; exit 1; }
  gh release view models-1 -R "$REPO" >/dev/null 2>&1 || gh release create models-1 -R "$REPO" --latest=false --title "语阅本机模型 1" --notes "语阅按需下载的本机离线模型：Kokoro-82M-v1.1-zh 离线旁白语音模型（Apache-2.0）、Cohere Transcribe 2.0 Nano / Full 14 语语音识别与对齐模型（Apache-2.0）、Silero VAD v6.2（MIT）、NVIDIA Sortformer v2.1 4 说话人分离模型（NVIDIA Open Model License）。"
  # shellcheck disable=SC2086
  gh release upload models-1 -R "$REPO" --clobber $FILES

  echo "=== 验证 GitHub Releases ($REPO / models-1) ==="
  for f in kokoro-v1_1-1.zip cohere-transcribe-2.0-nano-Q4_K_M.gguf cohere-transcribe-2.0-Q4_K_M.gguf silero-vad-v6.2-F32.gguf diar_streaming_sortformer_4spk-v2.1-Q8_0.gguf; do
    code=$(curl -sIL -o /dev/null -w '%{http_code}' "https://github.com/$REPO/releases/download/models-1/$f")
    echo "GitHub: $f → $code"
  done
fi

if [ -n "$MS_REPO" ]; then
  if command -v modelscope >/dev/null 2>&1; then
    MS_CMD="modelscope"
  elif command -v uvx >/dev/null 2>&1; then
    MS_CMD="uvx --from modelscope modelscope"
  else
    echo "未找到 modelscope CLI 或 uvx。请先安装并登录：" >&2
    echo "  pip install -U modelscope && modelscope login --token <ACCESS_TOKEN>" >&2
    exit 1
  fi
  echo "=== 上传模型到魔搭 ModelScope ($MS_REPO) ==="
  for path in $FILES; do
    name=$(basename "$path")
    echo "上传 $name → $MS_REPO"
    # shellcheck disable=SC2086
    $MS_CMD upload "$MS_REPO" "$path" "$name" --commit-message "upload $name"
  done

  if [ -n "$FONTS_DIR" ] && [ -d "$FONTS_DIR" ]; then
    echo "=== 上传字体到魔搭 ModelScope ($MS_REPO / fonts/) ==="
    for font in "$FONTS_DIR"/*.ttf "$FONTS_DIR"/*.otf; do
      [ -f "$font" ] || continue
      fname=$(basename "$font")
      echo "上传 fonts/$fname → $MS_REPO"
      # shellcheck disable=SC2086
      $MS_CMD upload "$MS_REPO" "$font" "fonts/$fname" --commit-message "upload fonts/$fname"
    done
  fi

  echo "=== 验证魔搭匿名直链与断点续传 (Range 206) ==="
  for name in $NAMES; do
    code=$(curl -sL -r 0-63 -o /dev/null -w '%{http_code}' "https://modelscope.cn/models/$MS_REPO/resolve/master/$name")
    echo "ModelScope: $name → HTTP $code"
  done
fi
