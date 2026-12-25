# 测试手册（调试命令 · 界面快照 · 真机盲区）

常规逻辑、书页排版、跨设备 WebDAV/S3 同步与主线 UI 已由自动化测试覆盖（`cargo test`、`reader` Playwright、`scripts/sync-*-e2e.mjs`、`e2e/` 与云端 `.github/workflows/ui-smoke.yml`）。本手册只保留两类内容：

1. **本地调试、界面快照与本地自更新命令**（平时查命令用）。
2. **自动化测不到的真机盲区**（大版本发版前按需抽检，其余常规功能不再重复手点）。

---

## 本地调试与隔离书库

**不要用自己的真书库测。** 用空目录启动即可模拟新装环境：

```sh
# Mac（仅 Debug 版支持 -debugLibrary）
# 注意：沙箱版无法写入 /tmp 或 /var/folders 等外部路径，须放在容器内路径（如 ~/yuyue-scratch）
#       或使用无沙箱副本；加 -debugNoKeychain 1 可避免打开设置页时弹 Keychain 权限框阻塞
open -n <调试版 .app 路径> --args -debugLibrary ~/yuyue-scratch -debugNoKeychain 1

# Windows（Debug / Release 均支持）
Yuyue.exe --library <一个空文件夹>
```

Android 测试机/模拟器用 `adb push <文件> /sdcard/Download/` 推样本后再从 App 导入。跨端自动化主线与 Windows 正式版视觉套件见 [e2e/README.md](../../e2e/README.md)。

- **常用测试样本**（位于 `fixtures/books/`）：`hongloumeng.epub`（中文长书）、`great-gatsby.epub` / `pride-and-prejudice.epub`（英文外文查词）、`beiying.{txt,epub}` 与 `beiying-gbk.txt`（编码识别）、`edge-cases.epub`、`sample.pdf`、`lecture-1.md`（Markdown）、`empty.txt` / `broken.epub`（异常边界）。
- **快速生成有声书样音**（macOS）：
  ```sh
  say -v Tingting -f fixtures/books/beiying.txt -o /tmp/beiying.m4a --file-format=m4af
  ```
- **测本地打包的离线语音模型**：在模型目录启动 `python3 -m http.server 8765`，Mac 调试版传入 `-debugKokoroURL http://127.0.0.1:8765/kokoro-v1_1-1.zip`（或 `-debugNeuTtsURL`）。

---

## 界面快照与全窗口图册

两套视觉工具分工不同，不要混淆：

| | 界面快照 | 全窗口图册 |
|---|---|---|
| 覆盖范围 | SwiftUI / Compose 自绘屏幕与弹层 | 系统权限框、Sparkle 更新窗、WebView 真书页 |
| 运行方式 | 夹具数据单测直接离屏渲染 | `scripts/window-catalog.sh` 启动完整 Mac App 逐窗截图 |
| 工具 | Apple：`swift-snapshot-testing`；Android：Compose Preview Screenshot Testing | `scripts/window-catalog.sh`、`scripts/window-gallery.py`、`DebugShots.swift` |

> `Snapshots.swift` / `PhoneSnapshot.swift` / `snapshot.rs` 是**数据快照**（导出书与划线），不是这里的界面截图。

参考图目录：
- Apple：`apple/YuyueSnapshotTests/__Snapshots__/ScreenCatalogTests/`
- Android：`android/app/src/screenshotTestDebug/reference/`

浏览器对比看图：`python3 scripts/snapshot-gallery.py`（打开 `build/snapshot-catalog/index.html`）；全窗口图册运行 `python3 scripts/window-gallery.py`。

### Apple 快照录制与校验

先编好核心和书页，再生成工程。macOS 与 iOS 模拟器各自独立录图；换机器或换系统版本若字形微变，在目标环境重录：

```sh
cd apple && xcodegen

# macOS 校验（缺图会自动落盘并报错，再跑一次即进入比对）
xcodebuild test -project Yuyue.xcodeproj -scheme Yuyue \
  -destination 'platform=macOS' \
  -only-testing:YuyueSnapshotTests \
  CODE_SIGNING_ALLOWED=NO

# iOS 模拟器校验（机型按 `xcrun simctl list devices available` 替换）
xcodebuild test -project Yuyue.xcodeproj -scheme Yuyue \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -only-testing:YuyueSnapshotTests \
  CODE_SIGNING_ALLOWED=NO

# 故意改了界面时整套重录（xcodebuild 只透传 TEST_RUNNER_ 前缀环境变量）
TEST_RUNNER_YY_SNAPSHOT_RECORD=all xcodebuild test -project Yuyue.xcodeproj -scheme Yuyue \
  -destination 'platform=macOS' \
  -only-testing:YuyueSnapshotTests \
  CODE_SIGNING_ALLOWED=NO
```

### Android 快照录制与校验

通过 `layoutlib` 在 JVM 直接渲染 `@Preview`，**不需要模拟器**（Mac 与 Linux 中文字形有差异，参考图须与校验环境一致）：

```sh
cd android
./gradlew :app:updateDebugScreenshotTest    # 录制 / 更新 reference PNG
./gradlew :app:validateDebugScreenshotTest  # 校验（差异报告见 android/app/build/reports/screenshotTest/preview/debug/index.html）
```

---

## 发版前真机盲区清单

以下仅列出自动测试覆盖不到的硬件、系统权限、真实账号与交互手感项（保留原章节编号以对应 `docs/parity.yaml` 与 `e2e/` 索引）：

### 一、阅读、查词与系统集成

- **`一.9a`（MDict 完整释义与原位调高）**：未导入 MDict 时不显示多余默认展开开关；已导入时按开关默认展开或收起；查短/长词条时短词条贴合内容，长词条可在弹窗原位调高（桌面拖拽/切换、移动顶条切换）并在上限内滚到底，重开仍在。
- **平台与真机手感**：
  - **Mac**：`⌘W` 关掉所有窗口后点程序坞图标能恢复书架；从访达双击 `.epub` 能直接打开。
  - **Windows**：从资源管理器双击 `.epub` / `.mobi` 能打开；切深浅色与简/繁/英无截断。
  - **Android**：音量键翻页（电子书与 PDF）；预测式返回与系统返回手势退回上一层而不直接闪退；横竖屏/分屏版面不乱。
  - **iPhone / iPad**：首次安装后杀进程重开一次，确认状态恢复正常。
  - **读屏与墨水屏**：VoiceOver / TalkBack 按钮朗读完整；实体墨水屏开启墨水屏模式无残影与黑块遮挡。

### 二、听书与离线语音

- **`二.4`（后台播放与硬件媒体控制）**：退出阅读页或退到后台继续听；锁屏卡片、通知栏、蓝牙耳机按键、Windows 任务栏媒体控制均能正常暂停与切句。
- **离线引擎与长时稳定性**：
  - **Kokoro**（轻离线旁白）、**NeuTTS Mini 1**（本机 9 语离线朗读与本地克隆）、**参考声音卡**（云端 ElevenLabs / Fish Audio 克隆）各自试听与切换正常，异常或发烫时不擅自静默切声。
  - 连续朗读 30 分钟不卡顿、不漏句、不重复，断网时回退系统声音不死等。

### 三、分角色和声剧

> 声剧与人物配音 UI 已暂停隐藏（后端保留），当前版本无需手测。

### 四、有声书离线转写与对齐

- 导入本地录音并与书架电子书配对，首次触发对齐时下载 **Cohere Transcribe 2.0** 模型（轻量通用 Nano 约 **319 MB**，高清精听 2.0 Full 约 **1.3 GB**），下载进度与断网重试正常。
- 完成后高亮跟随播放、未朗读部分（插图说明/注释）自动跳过、手动微调句起点生效；纯录音模式耳机上下首各跳 15 秒。

### 五、真机跨设备同步

- **`五.1`（真实云盘与双机同步）**：WebDAV 与 S3 核心协议已由 `scripts/sync-webdav-e2e.mjs` / `scripts/sync-s3-e2e.mjs` 自动化覆盖；真机重点抽检 **iCloud Drive**（双台 Apple 真机真实账号）与 **Google Drive** 双向同步（进度、划线、冲突保留两份、删书不复活），以及移动端蜂窝网络流量开关行为。

### 六、播客定时与局域网传书

- **后台定时写集**（Mac）：设定 25 分钟后的节目并 `⌘W` 关窗，确认菜单栏常驻、到点弹通知可直达播放，合盖 30 分钟再唤醒能自动补写。
- **Wi-Fi 传书**：电脑浏览器向同局域网手机传书成功入库。

### 七、本地软件自更新验签

1. 临时把 `apple/project.yml`、`android/app/build.gradle.kts` 与 `windows/Yuyue/Yuyue.csproj` 的版本号抬高一档，确保 `changelog/{zh-Hans,zh-Hant,en}.md` 有对应条目后运行：
   ```sh
   RELEASE_BASE=http://localhost:8000 scripts/publish-release.sh --local
   # Windows 另跑：windows/package-release.ps1 -BuildInstaller
   ```
   跑完后恢复版本号，安装旧版 App。
2. 在产物目录起本地静态服务：`cd dist/release-<新版本> && python3 -m http.server 8000`。
3. **Mac**：启动加 `-YYUpdateBase http://localhost:8000/`，检查更新、验签安装并重开，确认书库与划线完好。
4. **Android 模拟器**：`RELEASE_BASE` 改用 `http://10.0.2.2:8000`，启动加 `-e updateBase http://10.0.2.2:8000/` 验证覆盖安装。
5. 核对「稍后提醒」「跳过此版本」及**简 / 繁 / 英三语更新日志**展示正确。

### 八、异常与坏情况

- 下载离线模型中途断网再恢复：提示失败并可断点续传/重试，不留损坏半包。
- 磁盘空间接近耗尽时下载模型或合成有声书：提示空间不足且不崩溃。
