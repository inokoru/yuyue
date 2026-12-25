#!/bin/bash
# 发一版：四端一体打包（本机打 Mac / iOS / Android，同时并行触发 GitHub Actions 打 Windows x64 + arm64），
# 从三语真源 changelog/{zh-Hans,zh-Hant,en}.md 生成更新元数据，一次性建一个包含全四端产物的 GitHub 草稿 Release。
# 草稿不会被 App 查到（App 查的是最新一个正式 Release），在 GitHub 网页上点“发布”后才算发出去。
#
# 用法：scripts/publish-release.sh            四端打包、生成，建草稿 Release
#       scripts/publish-release.sh --beta 2   测试版：标签 v<版本>-beta.2，Release 标成预发布。
#           只有“更新渠道”选了测试版的 App 查得到它。编号照样要加一，正式版的编号要比它所有测试版都大。
#       scripts/publish-release.sh --cnb      同时把代码与全四端草稿 Release 同步到 CNB.cool（国内高速镜像）
#       scripts/publish-release.sh --no-windows  只发 Mac / iOS / Android，不触发云端 Windows 打包
#       scripts/publish-release.sh --local    只在本机生成 Mac / iOS / Android 到 dist/release-<版本>/，不碰 GitHub：
#           RELEASE_BASE=http://localhost:8000 scripts/publish-release.sh --local
#           (cd dist/release-<版本> && python3 -m http.server 8000)
#           Mac：open -a 语阅 --args -YYUpdateBase http://localhost:8000/
#           Android 模拟器：RELEASE_BASE 用 http://10.0.2.2:8000，再 -e updateBase http://10.0.2.2:8000/
#
# 环境变量：
#   RELEASE_BASE      下载地址前缀，默认这一版在 GitHub 上的下载地址
#   SPARKLE_KEY_FILE  Mac 更新包的签名私钥（Ed25519，base64），默认 ~/.config/yuyue/sparkle-ed25519.key
#                     公钥在 apple/project.yml 的 SPARKLE_PUBLIC_KEY；私钥丢了，已装的 Mac 版就收不到更新
#   SKIP_PACKAGE=1    用 dist/ 里已经打好的 Mac / iOS / Android 包，不重新打
#   SKIP_WINDOWS=1    跳过 Windows 云端打包（等同 --no-windows）
#   WINDOWS_ARCH      Windows 打包架构：both（默认）、x64 或 arm64
#   WINDOWS_RUN_ID    复用已有的 Windows Release 工作流运行 ID，跳过重新触发
#   ALLOW_UNPUSHED=1  允许本机 HEAD 与 origin/main 不一致时仍触发云端 Windows 打包
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
REPO="inokoru/yuyue"
LOCAL=0
SYNC_CNB=0
SKIP_WINDOWS="${SKIP_WINDOWS:-0}"
WIN_ARCH="${WINDOWS_ARCH:-both}"
WIN_RUN_ID="${WINDOWS_RUN_ID:-}"
BETA=""
while [ $# -gt 0 ]; do
  case "$1" in
    --local) LOCAL=1 ;;
    --cnb) SYNC_CNB=1 ;;
    --no-windows) SKIP_WINDOWS=1 ;;
    --beta) BETA="${2:?--beta 后面要写第几个测试版}"; shift ;;
    *) echo "不认识的参数：$1" >&2; exit 1 ;;
  esac
  shift
done

VERSION="$(sed -n 's/^ *MARKETING_VERSION: *//p' "$ROOT/apple/project.yml" | head -1)"
BUILD="$(sed -n 's/^ *CURRENT_PROJECT_VERSION: *//p' "$ROOT/apple/project.yml" | head -1)"
ANDROID_VERSION="$(sed -n 's/^ *versionName = "\(.*\)"/\1/p' "$ROOT/android/app/build.gradle.kts" | head -1)"
CODE="$(sed -n 's/^ *versionCode = \([0-9]*\)/\1/p' "$ROOT/android/app/build.gradle.kts" | head -1)"
WIN_VERSION="$(sed -n 's/.*<Version>\(.*\)<\/Version>.*/\1/p' "$ROOT/windows/Yuyue/Yuyue.csproj" | head -1)"
WIN_BUILD="$(sed -n 's/.*<FileVersion>.*\.\([0-9][0-9]*\)<\/FileVersion>.*/\1/p' "$ROOT/windows/Yuyue/Yuyue.csproj" | head -1)"
KEY="${SPARKLE_KEY_FILE:-$HOME/.config/yuyue/sparkle-ed25519.key}"
SHOWN="$VERSION${BETA:+-beta.$BETA}" # 更新提示里显示的版本，也是标签去掉 v
TAG="v$SHOWN"
BASE="${RELEASE_BASE:-https://github.com/$REPO/releases/download/$TAG}"
BASE="${BASE%/}"
OUT="$DIST/release-$VERSION"

# 每发一版，四端的版本号和内部构建号一起同步：Mac 按 CURRENT_PROJECT_VERSION，Android 按 versionCode，Windows 按 FileVersion 末位。
if [ "$VERSION" != "$ANDROID_VERSION" ] || [ "$VERSION" != "$WIN_VERSION" ]; then
  echo "版本号不一致：Apple=${VERSION}，Android=${ANDROID_VERSION}，Windows=${WIN_VERSION}" >&2
  exit 1
fi
if [ "$BUILD" != "$CODE" ] || [ "$BUILD" != "$WIN_BUILD" ]; then
  echo "构建号不一致：Apple=${BUILD}，Android=${CODE}，Windows=${WIN_BUILD}" >&2
  exit 1
fi
case "$WIN_ARCH" in
  both|x64|arm64) ;;
  *) echo "不支持的 WINDOWS_ARCH：${WIN_ARCH}（可选 both / x64 / arm64）" >&2; exit 1 ;;
esac
[ -f "$KEY" ] || { echo "没有签名私钥：$KEY" >&2; exit 1; }

yuyue() { cargo run -q --release --manifest-path "$ROOT/core/Cargo.toml" -p yuyue-cli -- "$@"; }

# 没写这一版的更新日志就不发：校验三语结构化真源 changelog/{zh-Hans,zh-Hant,en}.md。
node "$ROOT/scripts/release-notes.mjs" verify "$VERSION"

# —— Windows 云端打包：尽早触发，与本机 Mac / iOS / Android 编译并行跑 ——
WANT_WINDOWS=0
if [ "$LOCAL" != 1 ] && [ "$SKIP_WINDOWS" != 1 ]; then
  WANT_WINDOWS=1
fi

dispatch_windows() {
  if [ -n "$WIN_RUN_ID" ]; then
    echo "=== 复用已有 Windows Release 运行：#${WIN_RUN_ID}（arch=${WIN_ARCH}） ==="
    return
  fi

  local local_head remote_main
  local_head="$(git -C "$ROOT" rev-parse HEAD)"
  remote_main="$(git -C "$ROOT" ls-remote origin refs/heads/main | awk '{print $1}')"
  if [ "${ALLOW_UNPUSHED:-0}" != 1 ] && [ "$local_head" != "$remote_main" ]; then
    echo "本机 HEAD（${local_head:0:7}）尚未推送到 origin/main（${remote_main:0:7}）。" >&2
    echo "Windows 包在 GitHub Actions 上从 origin/main 编译，请先 git push origin main（或加 --no-windows / ALLOW_UNPUSHED=1）。" >&2
    exit 1
  fi

  echo "=== 触发 GitHub Actions 打包 Windows（v${VERSION} build ${BUILD}，arch=${WIN_ARCH}）==="
  local prev_id out_text
  prev_id="$(gh run list --repo "$REPO" --workflow=release-windows.yml --event=workflow_dispatch --limit 1 \
    --json databaseId --jq '.[0].databaseId // 0' 2>/dev/null || echo 0)"
  out_text="$(gh workflow run release-windows.yml --repo "$REPO" --ref main \
    -f version="$VERSION" \
    -f build_number="$BUILD" \
    -f arch="$WIN_ARCH" 2>&1)"
  echo "$out_text"
  WIN_RUN_ID="$(printf '%s\n' "$out_text" | sed -n 's|.*/actions/runs/\([0-9][0-9]*\).*|\1|p' | head -1)"

  if [ -z "$WIN_RUN_ID" ]; then
    for _ in $(seq 1 15); do
      sleep 2
      WIN_RUN_ID="$(gh run list --repo "$REPO" --workflow=release-windows.yml --event=workflow_dispatch --limit 5 \
        --json databaseId,headSha \
        | python3 -c '
import json, sys
runs = json.load(sys.stdin)
prev_id, sha = int(sys.argv[1] or 0), sys.argv[2]
for r in runs:
    rid = int(r.get("databaseId") or 0)
    if rid > prev_id and (not sha or r.get("headSha") == sha):
        print(rid)
        break
' "$prev_id" "$local_head")"
      [ -n "$WIN_RUN_ID" ] && break
    done
  fi
  [ -n "$WIN_RUN_ID" ] || { echo "未能获取刚触发的 Windows Release 运行 ID，请去 Actions 页面查看并通过 WINDOWS_RUN_ID=<id> 重试。" >&2; exit 1; }
  echo "Windows 云端打包已启动（run #${WIN_RUN_ID}），同时开始本机 Mac / iOS / Android 打包…"
}

collect_windows() {
  echo "=== 等待 Windows 云端打包完成（run #${WIN_RUN_ID}）==="
  if ! gh run watch "$WIN_RUN_ID" --repo "$REPO" --exit-status; then
    echo "Windows 云端打包失败：https://github.com/$REPO/actions/runs/$WIN_RUN_ID" >&2
    echo "修复后可带 SKIP_PACKAGE=1 重跑 scripts/publish-release.sh，无需重编 Mac / iOS / Android。" >&2
    exit 1
  fi

  local arches arch art_dir f base_name stable_name
  WIN_TMP="$(mktemp -d)"
  trap 'rm -rf "${WIN_TMP:-}"' EXIT
  gh run download "$WIN_RUN_ID" --repo "$REPO" --dir "$WIN_TMP"

  if [ "$WIN_ARCH" = "both" ]; then
    arches=(x64 arm64)
  else
    arches=("$WIN_ARCH")
  fi

  for arch in "${arches[@]}"; do
    art_dir="$WIN_TMP/yuyue-windows-$arch-v$VERSION"
    [ -d "$art_dir" ] || { echo "缺少 Windows 产物目录：$art_dir" >&2; exit 1; }
    while IFS= read -r -d '' f; do
      base_name="$(basename "$f")"
      case "$base_name" in
        *.zip|*-Setup.exe|SHA256SUMS-windows-*.txt|windows-update-*.json)
          cp "$f" "$OUT/$base_name"
          if [[ "$base_name" == Yuyue-"$VERSION"-windows-*-Setup.exe ]]; then
            stable_name="Yuyue-windows-${base_name#Yuyue-"$VERSION"-windows-}"
            cp "$f" "$OUT/$stable_name"
          fi
          ;;
      esac
    done < <(find "$art_dir" -type f -print0)
    [ -f "$OUT/Yuyue-$VERSION-windows-$arch-Setup.exe" ] || { echo "缺少 Windows $arch 安装包" >&2; exit 1; }
    [ -f "$OUT/Yuyue-$VERSION-windows-$arch.zip" ] || { echo "缺少 Windows $arch 绿色版 ZIP" >&2; exit 1; }
    [ -f "$OUT/windows-update-$arch.json" ] || { echo "缺少 windows-update-$arch.json" >&2; exit 1; }
    if [ -n "$BETA" ]; then
      python3 - "$OUT/windows-update-$arch.json" "$VERSION" "$SHOWN" "$TAG" <<'PY'
import json, sys
path, version, shown, tag = sys.argv[1:5]
u = json.load(open(path, encoding="utf-8"))
u["version"] = shown
if isinstance(u.get("url"), str):
    u["url"] = u["url"].replace(f"/releases/download/v{version}/", f"/releases/download/{tag}/")
json.dump(u, open(path, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
PY
    fi
  done
  echo "✓ Windows 产物已合入 $OUT"
}

if [ "$WANT_WINDOWS" = 1 ]; then
  dispatch_windows
fi

if [ "${SKIP_PACKAGE:-}" != 1 ]; then
  "$ROOT/scripts/package-release.sh" mac ios android
fi

DMG="$DIST/Yuyue-$VERSION-mac-arm64.dmg"
DMG_X64="$DIST/Yuyue-$VERSION-mac-x86_64.dmg"
IPA="$DIST/Yuyue-$VERSION-ios-unsigned.ipa"
APK="$DIST/Yuyue-$VERSION-android.apk"
APK_ARM64="$DIST/Yuyue-$VERSION-android-arm64-v8a.apk"
APK_ARMV7="$DIST/Yuyue-$VERSION-android-armeabi-v7a.apk"
APP="$ROOT/apple/build/release-mac/Build/Products/Release/Yuyue.app"
APP_X64="$ROOT/apple/build/release-mac-x86_64/Build/Products/Release/Yuyue.app"
if [ ! -f "$APK" ] || [ ! -f "$APK_ARM64" ] || [ ! -f "$APK_ARMV7" ]; then
  if [ "$LOCAL" = 1 ] \
    && [ -f "$DIST/Yuyue-$VERSION-android-test.apk" ] \
    && [ -f "$DIST/Yuyue-$VERSION-android-arm64-v8a-test.apk" ] \
    && [ -f "$DIST/Yuyue-$VERSION-android-armeabi-v7a-test.apk" ]; then
    APK="$DIST/Yuyue-$VERSION-android-test.apk"
    APK_ARM64="$DIST/Yuyue-$VERSION-android-arm64-v8a-test.apk"
    APK_ARMV7="$DIST/Yuyue-$VERSION-android-armeabi-v7a-test.apk"
  else
    echo "没有正式签名的 Android 全套 APK（universal / arm64-v8a / armeabi-v7a，需要 android/keystore.properties）。本机试可以加 --local。" >&2
    exit 1
  fi
fi
for f in "$DMG" "$DMG_X64" "$IPA" "$APP" "$APP_X64"; do [ -e "$f" ] || { echo "缺 $f" >&2; exit 1; }; done

rm -rf "$OUT"
mkdir -p "$OUT"

# —— Mac：Sparkle 用的 zip、签名、更新日志页、appcast.xml（Apple 芯片）与 appcast-x86_64.xml（Intel） ——
# 发布附件统一用不带版本号的固定文件名，使 /releases/latest/download/Yuyue-* 永久指向最新版。
ZIP="Yuyue-mac-arm64.zip"
ZIP_X64="Yuyue-mac-x86_64.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP_X64" "$OUT/$ZIP_X64"
SIGN_UPDATE="$(find "$ROOT/apple/build/release-mac/SourcePackages/artifacts" "$ROOT/apple/build/release-mac-x86_64/SourcePackages/artifacts" -path '*Sparkle*/bin/sign_update' -type f 2>/dev/null | head -1)"
[ -n "$SIGN_UPDATE" ] || { echo "找不到 Sparkle 的 sign_update（先打一次 Mac 包）" >&2; exit 1; }
SIG="$("$SIGN_UPDATE" --ed-key-file "$KEY" "$OUT/$ZIP")" # sparkle:edSignature="…" length="…"
SIG_X64="$("$SIGN_UPDATE" --ed-key-file "$KEY" "$OUT/$ZIP_X64")"

page() { # 语言 标题 → 更新窗口里显示的那页（字体、纸色和 App 一样，深色跟系统）
  cat <<HTML
<!doctype html>
<html lang="$1"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>$2</title>
<style>
  :root { color-scheme: light dark; --bg: #F8F5F0; --t1: #2A2B2E; --t2: #5D5A55; --t3: #8A8682; --chip: rgba(42,43,46,0.07); }
  @media (prefers-color-scheme: dark) { :root { --bg: #1A1613; --t1: #EDEDEE; --t2: #B9B6B1; --t3: #8E8C89; --chip: rgba(255,255,255,0.1); } }
  body { margin: 0; padding: 18px 22px; background: var(--bg); color: var(--t1);
         font: 14px/1.75 -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif; -webkit-font-smoothing: antialiased; }
  h1 { font: 600 18px/1.3 "Songti SC", "STSong", serif; margin: 0 0 2px; }
  .date { color: var(--t3); font-size: 12px; margin-bottom: 12px; }
  .lead { color: var(--t2); margin: 0 0 14px; }
  h2 { font-size: 13px; font-weight: 600; color: var(--t3); letter-spacing: 0.02em; margin: 14px 0 6px; }
  ul { margin: 0; padding-left: 1.15em; }
  li { margin: 0 0 7px; }
  strong { font-weight: 600; color: var(--t1); }
  .plat { display: inline-block; font-size: 11px; line-height: 1.4; padding: 0 5px; margin: 0 2px;
          border-radius: 4px; background: var(--chip); color: var(--t2); vertical-align: 1px; }
  code { font: 12.5px ui-monospace, SFMono-Regular, Menlo, monospace; padding: 1px 4px; border-radius: 4px; background: var(--chip); }
</style></head><body>
<h1>$2</h1>
<div class="date">$3</div>
$4
</body></html>
HTML
}
DATE="$(node "$ROOT/scripts/release-notes.mjs" date "$VERSION")"
HTML_ZH="$(node "$ROOT/scripts/release-notes.mjs" html "$VERSION" zh-Hans)"
HTML_ZH_HANT="$(node "$ROOT/scripts/release-notes.mjs" html "$VERSION" zh-Hant)"
HTML_EN="$(node "$ROOT/scripts/release-notes.mjs" html "$VERSION" en)"
page zh-Hans "语阅 $VERSION" "$DATE" "$HTML_ZH" > "$OUT/notes-zh.html"
page zh-Hant "語閱 $VERSION" "$DATE" "$HTML_ZH_HANT" > "$OUT/notes-zh-Hant.html"
page en "Yuyue $VERSION" "$DATE" "$HTML_EN" > "$OUT/notes-en.html"

PUBDATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
write_appcast() { # out-file zip-name sig-attrs
  cat > "$1" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>语阅</title>
    <item>
      <title>$SHOWN</title>
      <pubDate>$PUBDATE</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>$BASE/notes-en.html</sparkle:releaseNotesLink>
      <sparkle:releaseNotesLink xml:lang="zh-Hans">$BASE/notes-zh.html</sparkle:releaseNotesLink>
      <sparkle:releaseNotesLink xml:lang="zh-Hant">$BASE/notes-zh-Hant.html</sparkle:releaseNotesLink>
      <sparkle:fullReleaseNotesLink>https://github.com/$REPO/blob/main/CHANGELOG.md</sparkle:fullReleaseNotesLink>
      <enclosure url="$BASE/$2" type="application/octet-stream" $3 />
    </item>
  </channel>
</rss>
XML
}
write_appcast "$OUT/appcast.xml" "$ZIP" "$SIG"
write_appcast "$OUT/appcast-x86_64.xml" "$ZIP_X64" "$SIG_X64"

# —— Android、iPhone：update.json ——
APK_NAME="Yuyue-android.apk"
APK_ARM64_NAME="Yuyue-android-arm64-v8a.apk"
APK_ARMV7_NAME="Yuyue-android-armeabi-v7a.apk"
cp "$APK" "$OUT/$APK_NAME"
cp "$APK_ARM64" "$OUT/$APK_ARM64_NAME"
cp "$APK_ARMV7" "$OUT/$APK_ARMV7_NAME"
SIZE="$(stat -f %z "$OUT/$APK_NAME")"
SHA="$(shasum -a 256 "$OUT/$APK_NAME" | cut -d' ' -f1)"
SIZE_ARM64="$(stat -f %z "$OUT/$APK_ARM64_NAME")"
SHA_ARM64="$(shasum -a 256 "$OUT/$APK_ARM64_NAME" | cut -d' ' -f1)"
SIZE_ARMV7="$(stat -f %z "$OUT/$APK_ARMV7_NAME")"
SHA_ARMV7="$(shasum -a 256 "$OUT/$APK_ARMV7_NAME" | cut -d' ' -f1)"
# 发版时在 dist/ 临时生成旧版兼容的平铺 CHANGELOG.md（不提交进 git），供旧版 App 与 update.json 读取。
node "$ROOT/scripts/release-notes.mjs" legacy-changelog > "$OUT/CHANGELOG.md"
PAGE="https://github.com/$REPO/releases/tag/$TAG"
yuyue update-json "$OUT/CHANGELOG.md" "$VERSION" "$CODE" "$PAGE" \
  "$BASE/$APK_NAME" "$SIZE" "$SHA" "$BASE/CHANGELOG.md" \
  --abi arm64-v8a "$BASE/$APK_ARM64_NAME" "$SIZE_ARM64" "$SHA_ARM64" \
  --abi armeabi-v7a "$BASE/$APK_ARMV7_NAME" "$SIZE_ARMV7" "$SHA_ARMV7" \
  > "$OUT/update.json"
# 测试版和它的正式版同一个版本号，更新提示里要分得开：显示成 0.2.0-beta.1。新旧按编号比，不看这个。
if [ -n "$BETA" ]; then
  python3 - "$OUT/update.json" "$SHOWN" <<'PY'
import json, sys
path, shown = sys.argv[1], sys.argv[2]
u = json.load(open(path, encoding="utf-8"))
u["version"] = shown
json.dump(u, open(path, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
PY
fi

cp "$DMG" "$OUT/Yuyue-mac-arm64.dmg"
cp "$DMG_X64" "$OUT/Yuyue-mac-x86_64.dmg"
cp "$IPA" "$OUT/Yuyue-ios-unsigned.ipa"
node "$ROOT/scripts/release-notes.mjs" github "$VERSION" --tag "$TAG" > "$DIST/release-$VERSION-notes.md"

if [ "$WANT_WINDOWS" = 1 ]; then
  collect_windows
fi

if [ "$LOCAL" = 1 ]; then
  echo "生成在 ${OUT}（没有上传）"
  exit 0
fi

# 只建草稿：在网页上看过、自己试过更新，再点“发布”。
gh release create "$TAG" --repo "$REPO" --draft ${BETA:+--prerelease} --target main \
  --title "语阅 $VERSION${BETA:+ 测试版 $BETA}" --notes-file "$DIST/release-$VERSION-notes.md" "$OUT"/*
PLATFORMS="Mac / iOS / Android"
[ "$WANT_WINDOWS" = 1 ] && PLATFORMS="$PLATFORMS / Windows"
echo "草稿 Release 建好了：${TAG}（含 ${PLATFORMS}）。在 GitHub 上点“发布”之前，App 都查不到它。"
if [ "$SYNC_CNB" = 1 ]; then
  "$ROOT/scripts/sync-cnb.py" "$VERSION" ${BETA:+--beta "$BETA"} --draft
  echo "CNB 草稿也同步好了；确认无误后运行 scripts/sync-cnb.py $VERSION ${BETA:+--beta $BETA} 即可正式公开。"
else
  echo "确认发布后，运行 scripts/sync-cnb.py $VERSION ${BETA:+--beta $BETA} 同步到 CNB 国内高速镜像。"
fi
