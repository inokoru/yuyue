#!/bin/bash
# 打包发布文件到 dist/：Mac 的 .dmg（Apple 芯片 + Intel）、iPhone 未签名的 .ipa、Android 的 .apk（arm64-v8a / armeabi-v7a / 通用）。
# 用法：scripts/package-release.sh [mac | mac-arm64 | mac-x86_64] [ios] [android | android-arm64]     不写就全打
#
# Mac 和 iPhone 不用开发者证书：Mac 是临时签名，.ipa 由用户安装时自己签。
# Android 要 android/keystore.properties。没有的话用调试密钥签，文件名带 -test，只能自己试，
# 不能发布：换了密钥，用户就没法覆盖升级。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
# Rust 会把源文件的绝对路径编进程序，换掉，发布文件里就没有本机的用户名和目录。
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$HOME=~ --remap-path-prefix=$ROOT=."
# AirTraffic / AirFeedback 密钥：可由环境变量 YUYUE_AIR_APP_KEY 或 ~/.config/yuyue/air-app-key 注入（留空则构建默认关闭遥测与直连反馈）。
if [ -z "${YUYUE_AIR_APP_KEY:-}" ] && [ -f "$HOME/.config/yuyue/air-app-key" ]; then
  YUYUE_AIR_APP_KEY="$(tr -d '\r\n' < "$HOME/.config/yuyue/air-app-key")"
fi
export YUYUE_AIR_APP_KEY="${YUYUE_AIR_APP_KEY:-}"
# 同步 · Google Drive (Apple iOS/macOS OAuth Client ID)：可由环境变量 GOOGLE_CLIENT_ID 或 ~/.config/yuyue/google-client-id 注入。
if [ -z "${GOOGLE_CLIENT_ID:-}" ] && [ -f "$HOME/.config/yuyue/google-client-id" ]; then
  GOOGLE_CLIENT_ID="$(tr -d '\r\n' < "$HOME/.config/yuyue/google-client-id")"
fi
export GOOGLE_CLIENT_ID="${GOOGLE_CLIENT_ID:-}"
# 同步 · Google Drive (Android 浏览器 PKCE 兜底 Desktop OAuth)：可由环境变量 YUYUE_GOOGLE_DESKTOP_CLIENT_ID / _SECRET 或 ~/.config/yuyue/google-desktop-client-{id,secret} 注入。
if [ -z "${YUYUE_GOOGLE_DESKTOP_CLIENT_ID:-}" ] && [ -f "$HOME/.config/yuyue/google-desktop-client-id" ]; then
  YUYUE_GOOGLE_DESKTOP_CLIENT_ID="$(tr -d '\r\n' < "$HOME/.config/yuyue/google-desktop-client-id")"
fi
if [ -z "${YUYUE_GOOGLE_DESKTOP_CLIENT_SECRET:-}" ] && [ -f "$HOME/.config/yuyue/google-desktop-client-secret" ]; then
  YUYUE_GOOGLE_DESKTOP_CLIENT_SECRET="$(tr -d '\r\n' < "$HOME/.config/yuyue/google-desktop-client-secret")"
fi
export YUYUE_GOOGLE_DESKTOP_CLIENT_ID="${YUYUE_GOOGLE_DESKTOP_CLIENT_ID:-}"
export YUYUE_GOOGLE_DESKTOP_CLIENT_SECRET="${YUYUE_GOOGLE_DESKTOP_CLIENT_SECRET:-}"

want=("$@")
[ ${#want[@]} -eq 0 ] && want=(mac ios android)
wants() { [[ " ${want[*]} " == *" $1 "* ]]; }
wants_mac_arm64() { wants mac || wants mac-arm64; }
wants_mac_x86_64() { wants mac || wants mac-x86_64 || wants mac-intel; }
wants_any_mac() { wants_mac_arm64 || wants_mac_x86_64; }
wants_any_android() { wants android || wants android-arm64; }

VERSION="$(sed -n 's/^ *MARKETING_VERSION: *//p' "$ROOT/apple/project.yml" | head -1)"
ANDROID_VERSION="$(sed -n 's/^ *versionName = "\(.*\)"/\1/p' "$ROOT/android/app/build.gradle.kts" | head -1)"
if [ "$VERSION" != "$ANDROID_VERSION" ]; then
  echo "版本不一致：apple/project.yml 是 ${VERSION}，android/app/build.gradle.kts 是 $ANDROID_VERSION" >&2
  exit 1
fi
mkdir -p "$DIST"

if wants_any_mac || wants ios || wants_any_android; then
  (cd "$ROOT/reader" && node scripts/build.mjs)
fi

if wants ios; then
  "$ROOT/apple/build-core.sh"
  (cd "$ROOT/apple" && xcodegen generate --quiet)
elif wants_any_mac; then
  "$ROOT/apple/build-core.sh" --mac
  (cd "$ROOT/apple" && xcodegen generate --quiet)
fi

apple_build() { # destination derived-data-folder [settings…]
  local destination="$1" derived="$2"
  shift 2
  local extra=()
  if [ -n "${YUYUE_AIR_APP_KEY:-}" ]; then
    extra+=("YUYUE_AIR_APP_KEY=$YUYUE_AIR_APP_KEY")
  fi
  if [ -n "${GOOGLE_CLIENT_ID:-}" ]; then
    extra+=("GOOGLE_CLIENT_ID=$GOOGLE_CLIENT_ID")
  fi
  xcodebuild -project "$ROOT/apple/Yuyue.xcodeproj" -scheme Yuyue -configuration Release \
    -destination "$destination" -derivedDataPath "$derived" ${extra[@]+"${extra[@]}"} "$@" build -quiet
}

mac_dmg() { # arch derived-data-folder
  local arch="$1" derived="$2"
  apple_build 'generic/platform=macOS' "$derived" "ARCHS=$arch" ONLY_ACTIVE_ARCH=NO
  local stage out
  stage="$(mktemp -d)"
  ditto "$derived/Build/Products/Release/Yuyue.app" "$stage/Yuyue.app"
  ln -s /Applications "$stage/Applications"
  out="$DIST/Yuyue-$VERSION-mac-$arch.dmg"
  rm -f "$out"
  hdiutil create -quiet -volname "语阅 $VERSION" -srcfolder "$stage" -format UDZO "$out"
  rm -rf "$stage"
  echo "$out"
}

if wants_mac_arm64; then
  mac_dmg arm64 "$ROOT/apple/build/release-mac"
fi

if wants_mac_x86_64; then
  mac_dmg x86_64 "$ROOT/apple/build/release-mac-x86_64"
fi

if wants ios; then
  derived="$ROOT/apple/build/release-ios"
  # SIDELOAD: 自己签名装的版本自己查更新（App Store 版不查）。
  apple_build 'generic/platform=iOS' "$derived" CODE_SIGNING_ALLOWED=NO 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SIDELOAD'
  stage="$(mktemp -d)"
  mkdir "$stage/Payload"
  ditto "$derived/Build/Products/Release-iphoneos/Yuyue.app" "$stage/Payload/Yuyue.app"
  out="$DIST/Yuyue-$VERSION-ios-unsigned.ipa"
  rm -f "$out"
  (cd "$stage" && zip -qry "$out" Payload)
  rm -rf "$stage"
  echo "$out"
fi

if wants android; then
  "$ROOT/android/build-core.sh"
  gradle_extra=()
  [ -n "${YUYUE_AIR_APP_KEY:-}" ] && gradle_extra+=("-PairAppKey=$YUYUE_AIR_APP_KEY")
  [ -n "${YUYUE_GOOGLE_DESKTOP_CLIENT_ID:-}" ] && gradle_extra+=("-PgoogleClientId=$YUYUE_GOOGLE_DESKTOP_CLIENT_ID")
  [ -n "${YUYUE_GOOGLE_DESKTOP_CLIENT_SECRET:-}" ] && gradle_extra+=("-PgoogleClientSecret=$YUYUE_GOOGLE_DESKTOP_CLIENT_SECRET")
  (cd "$ROOT/android" && ./gradlew --quiet :app:assembleRelease -PsplitApks ${gradle_extra[@]+"${gradle_extra[@]}"})
  suffix=""
  if [ ! -f "$ROOT/android/keystore.properties" ]; then
    suffix="-test"
    echo "没有 android/keystore.properties：这些 APK 用调试密钥签名，不能发布。" >&2
  fi
  apk_dir="$ROOT/android/app/build/outputs/apk/release"
  for pair in \
    "app-arm64-v8a-release.apk:Yuyue-$VERSION-android-arm64-v8a$suffix.apk" \
    "app-armeabi-v7a-release.apk:Yuyue-$VERSION-android-armeabi-v7a$suffix.apk" \
    "app-universal-release.apk:Yuyue-$VERSION-android$suffix.apk"
  do
    src="$apk_dir/${pair%%:*}"
    out="$DIST/${pair##*:}"
    cp "$src" "$out"
    echo "$out"
  done
elif wants android-arm64; then
  "$ROOT/android/build-core.sh" --arm64
  gradle_extra=()
  [ -n "${YUYUE_AIR_APP_KEY:-}" ] && gradle_extra+=("-PairAppKey=$YUYUE_AIR_APP_KEY")
  [ -n "${YUYUE_GOOGLE_DESKTOP_CLIENT_ID:-}" ] && gradle_extra+=("-PgoogleClientId=$YUYUE_GOOGLE_DESKTOP_CLIENT_ID")
  [ -n "${YUYUE_GOOGLE_DESKTOP_CLIENT_SECRET:-}" ] && gradle_extra+=("-PgoogleClientSecret=$YUYUE_GOOGLE_DESKTOP_CLIENT_SECRET")
  (cd "$ROOT/android" && ./gradlew --quiet :app:assembleRelease -Pabi=arm64-v8a ${gradle_extra[@]+"${gradle_extra[@]}"})
  suffix=""
  if [ ! -f "$ROOT/android/keystore.properties" ]; then
    suffix="-test"
    echo "没有 android/keystore.properties：这个 APK 用调试密钥签名，不能发布。" >&2
  fi
  out="$DIST/Yuyue-$VERSION-android-arm64-v8a$suffix.apk"
  cp "$ROOT/android/app/build/outputs/apk/release/app-release.apk" "$out"
  echo "$out"
fi
