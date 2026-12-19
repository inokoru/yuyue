# 更新日志 · Changelog

每一版一节，最新的在最上面。App 里的“更新日志”和更新提示都从这里来。

Each version has a section, newest first. The app's changelog page and update notices come from here.

## 0.3.1 · 2026-12-19

### zh
- 翻页与全端流畅度大幅提速：四端消除连续滚动跨章白闪、英文书横滑卡顿与翻页末段回弹；优化核心查询、书页缓存与各端列表渲染，翻页、切换标签与大书库加载更顺滑；修复 Android 墨水屏极速翻页半屏残影。
- 精细间距控制、独立页边距与 PDF 横向双页：四端新增行距/段距/字距精细微调与上下左右独立页边距（支持按住对比原版），新增隐藏章节信息、隐藏底栏与底部细线开关，并为单字重宋体补齐光学字重合成；支持点击翻页左右区域互换；PDF 阅读器新增横向翻页与双页对开模式。
- 外文释义样式自定义与 AI 书伴读懂笔记：难词行间释义新增 5 档预设、70%–160% 连续缩放滑块与颜色自定义，查词发音默认跟随阅读音色并支持独立选择与试听；AI 书伴支持在已读防剧透范围内检索你的划线与想法（可随时开关）；四端新增书籍备注编辑。
- TXT 智能分章升级与 Windows 体验焕新：重构 TXT 编码识别与结构化分章，提供快捷分章规则预设并移除干扰阅读的提示角标，保留破折号署名独立成段；Windows 全新设计拖放导入浮层、窄窗口顶栏自适应，并修复虚拟桌面切换时 WebView2 遮挡点击与书伴中文粗体不均问题。
- 多端稳定性、同步与交互细节修复：iOS 修复离线语音识别后台闪退、iCloud 文件夹权限与 PDF 进度同步，统一菜单勾选对齐并新增移动端间距卡片；Android 补齐 Google Drive 浏览器登录兜底、系统语音防中断、加密 PDF 划线与白屏自愈；四端统一后台混音开关、精简护眼休息提示，并修复更新弹窗日志范围与 macOS 语音来源配置入口。

### en
- Faster page turns & smoother UI across all platforms: eliminated continuous-scroll chapter-crossing flashes, horizontal paging stutter in English books, and post-turn bounce; accelerated core queries, page caches, and native list/icon rendering across macOS, iOS, Android, and Windows; fixed Android e-ink half-page tile flash on instant turns.
- Fine spacing controls, independent margins & PDF spreads: added fine line/paragraph/letter spacing sliders with hold-to-compare and independent page margins across all four platforms, plus chapter-meta/footer/hairline toggles and optical font-weight synthesis for single-weight Songti fonts; added left/right tap-to-turn swap; added horizontal and two-page spread modes for PDFs.
- Custom inline gloss styling & notes-aware Book Companion: added 5 presets plus a 70%–160% continuous size slider and color customization for difficult-word glosses, with lookup pronunciation following your reading voice or a custom voice; Book Companion can now search your spoiler-safe highlights and thoughts (opt-out toggle included); added book comment editing across all platforms.
- Smarter TXT chaptering & Windows polish: upgraded TXT encoding detection and structural chaptering with rule presets, removed passive doubt banners, and preserved dash-attributed lines; redesigned the Windows drag-and-drop import stage, adapted narrow reader chrome, and fixed virtual-desktop WebView2 click swallowing and uneven CJK bold weights in Companion.
- Stability, sync & UI fixes: fixed iOS background ASR watchdog crashes, iCloud folder permissions, PDF progress sync, dropdown checkmark alignment, and mobile spacing sheets; added Android Google Drive browser OAuth fallback, resilient system TTS, owner-encrypted PDF highlighting, and blank-page recovery; unified mix-with-others audio, simplified break reminders, and fixed update prompt notes and macOS voice-source controls.

## 0.3.0 · 2026-12-13

### zh
- 桌面书词上线，支持自由定制外观：四端新增悬浮「桌面书词」，听书时可直接在桌面或其它应用上方看词；支持挑选多种背景风格、自定义背景颜色、背景图片与透明度；手机端播放胶囊也全新改版，操作更顺手。
- 离线语音识别与全新跟读练习：新增本地离线 14 国语言语音识别，断网也能听写与生成字幕；四端重做「开口跟读」体验，支持对照译文、原音进度同步、单词精练与原音/录音对比回听；Fish Audio 音色库支持分页浏览、搜索与按 ID 添加。
- 竖排阅读、PDF 横屏与划词查译升级：阅读器新增古籍/繁体竖排模式与右向左翻页；PDF 阅读器支持横屏显示与页面自适应；划词新增常用网页搜索快捷入口与多引擎翻译，支持六角括号中文注释弹窗，选词时自动跳过注音更准确。
- 自定义主题色与定时休息：四端支持自定义全局主题强调色，阅读界面与按钮配色同步生效；新增统一的睡眠定时与护眼休息提醒；有声书音量调节收纳到弹出面板中，界面更清爽。
- Google Drive 云同步与流畅度提升：四端修复并正式开放 Google Drive 云端同步；大幅减少翻页、切换与后台同步时的卡顿；修复了 Android 锁屏后翻页失灵、iOS 文件导入与 TXT 分享异常、macOS 偶发空白页或重复弹窗，以及 Windows 桌词透明度与样式问题。

### en
- Desktop Book-Lyrics with custom looks: added floating Desktop Book-Lyrics across all four platforms so you can follow along while using other apps, complete with backdrop presets, custom background colors, background images, and opacity control; redesigned the mobile playback capsule for easier one-handed use.
- Offline 14-language speech recognition & redesigned shadowing: added on-device speech recognition for 14 languages; rebuilt shadowing practice on all platforms with side-by-side translations, synced original-audio progress, word drills, and original-vs-recording playback comparison; added paging, search, and voice ID lookup for Fish Audio.
- Vertical reading, PDF landscape & smarter lookup: added vertical reading mode with right-to-left paging; added landscape and page-fit modes for PDFs; upgraded text selection with quick web-search shortcuts, multi-engine translation, CJK footnote popups, and cleaner selection that skips ruby annotations.
- Custom accent colors & sleep timer: customize your app accent color across all four platforms; added a unified sleep timer and reading-break reminder; moved audiobook volume controls into a cleaner popover.
- Google Drive sync & smoother performance: enabled Google Drive cloud sync across all platforms; reduced stutters during paging and background sync; fixed Android swipe recovery after unlocking, iOS file import and TXT sharing, macOS blank pages and duplicate launch windows, and Windows caption opacity and styling.

## 0.2.5 · 2026-12-08

### zh
- 阅读纸张支持自定义背景图：四端「我的纸」新增本地选图、主色自适应、铺满/拉伸/平铺模式与不透明度调节；优化行内生僻字图片与公式缩放融合；macOS 排版卡片统一为 5 列纸张网格与 `+ 新建` 砖块，修复墨水屏预览自定义纸张时浮卡重置。
- 全书稳定页数与底栏进度切换：全端阅读底栏、顶栏与目录头部展示校准后的全书总页数，支持在「页数 / 本章 / 剩余」三种模式间切换。
- PDF 自动切白边与移动端对齐：四端 PDF 阅读器新增「自动切白边」开关；iOS 补齐书内搜索与目录/笔记分段面板；Android 全面补齐目录书签、书内搜索、长按拖拽选词、6 种划线高亮、想法编辑与撤销提示。
- 书架列表视图与多选打磨：macOS、iOS、Android 新增书架「列表视图」（对齐 Windows）；全端统一语义绿多选勾选、升级远程书库连接失败提示并统一 `drop.halffull` 外观图标；macOS 统一毛玻璃多选胶囊与原地切换按钮，并修复 macOS 26+ 卡片圆角裁切。
- 听书对齐、笔记索引与存储拆分：Windows 补齐跨设备有声书时间轴回读与同步微调；Android 与 Windows 补齐逐句模式同步与长时间暂停智能回退；Apple 补齐有声书不确定对齐标旗；四端接入持久化笔记索引并在存储页新增「重建索引」与独立的「排版缓存」体积拆分。
- 同步省流、窗口记忆与兼容性修复：全端切换事件驱动同步以大幅减少 WebDAV 轮询；Windows 自动记住主窗口位置、尺寸、多屏 DPI 状态与迷你播放器位置；修复含冒号等特殊路径 EPUB 资源、目录锚点指向 `<body>`、TXT 书名未闭合书名号与章节缓存自愈问题。

### en
- Custom reading paper backgrounds & typography: import background images into My Paper across all four platforms with dominant-color adaptation, cover/stretch/tile fit modes, and opacity control; fit inline rare-character glyph images to line height; aligned macOS TypesetCard to a 5-column paper grid with a `+ New` tile and fixed e-ink preview state resets.
- Stable whole-book page counts & footer switcher: display calibrated total book pages in the reading footer, top bar, and TOC header across all platforms, with a 3-mode footer switcher (Pages / Chapter / Left).
- PDF auto-crop margins & mobile parity: added automatic white-margin cropping on macOS, iOS, Android, and Windows; added iOS in-PDF search and segmented TOC/Notes sheets; brought Android PDF reading to full parity with bookmarks, search, draggable text selection, 6-style highlights, thoughts, and undo banners.
- Shelf list view & multi-select polish: added List View to macOS, iOS, and Android bookshelves (matching Windows); unified semantic-green multi-select checkmarks, upgraded remote library error screens, and updated style icons across all platforms; unified macOS glass selection capsules, zero-shift Select/Done toggles, and fixed macOS 26+ card corner clipping.
- Audiobook sync, notes search index & storage clarity: added synced audiobook timeline readback and nudges on Windows, step-mode sync and smart TTS rewind on Android/Windows, and unsure alignment stretch flags on Apple; wired the persistent SQLite notes index with a manual Rebuild Index action and split clearable Layout Cache from book file sizes in Storage across all four platforms.
- Event-driven sync, Windows placement & import fixes: switched to event-driven sync to cut WebDAV polling; persisted Windows main window size, position, DPI/Snap state, and Mini Player placement; fixed EPUB imports with colon paths or body-id TOC targets, preserved unmatched Chinese book marks in TXT titles, and self-healed intact section caches.

## 0.2.4 · 2026-12-07

### zh
- 阅读器支持 EPUB 出版商内嵌字体、多关键词自动配色与划词直接上色，点词查词可直接切换词条。
- macOS 与 Windows 新增自动隐藏悬浮阅读胶囊条与独立书伴窗口；Windows 换用新版顶部标签栏与远程书库界面。
- 听书支持单书独立音量与 150% 响度增益；播客支持正文与字幕同步跟随。
- macOS 与手机端书架阅读状态升级为素签样式；支持笔记多选、桌面框选多选与移动端批量加入合集。
- 支持关联本地文件夹与 ZIP 书包、缓存管理与最近删除恢复；移动端新增蜂窝网络同步开关。
- 全端优化翻页、滚动与大书库加载性能。

### en
- Reader: added embedded EPUB publisher fonts, multi-keyword color rules, one-tap selection coloring, and seamless word lookup switching.
- Desktop: added an auto-hiding floating reader capsule and detached Book Companion window on macOS and Windows, plus a refreshed Windows tab strip and remote library dialog.
- Audio: added per-book volume with up to 150% loudness boost and live podcast subtitle follow-along.
- Shelf & Notes: redesigned reading status tags on macOS, iOS, and Android, and added Notes multi-select, desktop marquee selection, and mobile batch Add to Collection.
- Storage & Sync: added local folder and ZIP source linking, cache management, recently deleted restore, and mobile cellular sync controls.
- Performance: faster page turns, scrolling, and large-library loading across all platforms.

## 0.2.3 · 2026-12-05

### zh
- 开书更快，且不再打断后台音频：全端缩短开书白屏等待时间（iOS 复用预热阅读页，首屏随字体就绪立即落版），耗时较长时展示轻巧的翻页准备动效；从书架打开书不再意外停止正在听的声音或自动起播有声书，书页内嵌音视频也改为需手动点击才播放。
- Android 跨设备进度同步升级：EPUB / TXT、PDF 与有声书阅读页新增跨设备进度提示，收到其他设备新进度时实时提示跳转；同步页设备列表现展示各设备最近在读的书、进度百分比与时间；切回前台自动同步、离开书籍或退回后台立即推送进度，并加固 WebDAV 与 Google Drive 同步稳定性。
- Android 脚注原位查看、冷启动续读与翻页加固：点击 EPUB 脚注改为原位弹出卡片，无需整页刷新即可看注；修复冷启动或后台回收重建后未能回到上次阅读书籍的问题；加固分页 WebView 渲染与跨章跳转，减少白屏卡顿。
- Windows 界面缩放、划线取消撤销与笔记崩溃修复：修复界面字体缩放与大字号下划词浮卡按钮截断问题；修复打开笔记面板时波浪线/下划线/点线高亮可能引起的布局崩溃；EPUB 与 PDF 阅读器补齐划线取消按钮、再点当前样式取消、右键/重选编辑、撤销提示与 `Ctrl+Z` / `Delete` 快捷键；统一双色书伴图标与工具栏对齐，并补齐广播剧实验性标注的英文与繁体词条。

### en
- Faster book opening & uninterrupted background audio: shortened blank opening waits across platforms (reusing the warmed reader on iOS and settling first layout as soon as fonts are ready), with a compact page-turn indicator during longer loads; opening a book from the shelf no longer interrupts background playback or auto-starts audiobooks, and embedded page media now requires a manual tap to play.
- Android cross-device progress sync upgrades: added live cross-device progress prompts in EPUB/TXT, PDF, and audiobook readers; updated Android's sync device list to show each device's last-read book, progress percentage, and timestamp; synced automatically on foreground return, pushed pending progress on book close or backgrounding, and hardened WebDAV and Google Drive sync reliability.
- Android in-place footnotes, cold-launch restore & WebView hardening: tapping EPUB footnotes on Android now opens an in-place card without reloading the whole section; fixed restoring the last-read book on cold launch or process recreation; hardened paginated WebView rendering and cross-chapter navigation against blank-paint stalls.
- Windows UI typography scaling, highlight cancel/undo & Notes crash fix: fixed UI text scaling across dynamic reader panes and auto-sized selection cards at larger scales; fixed a layout cycle crash when opening Notes with wavy, underline, or dotted highlights; added a cancel button, active-style toggle-off, right-click/re-selection editing, undo banner, and `Ctrl+Z` / `Delete` shortcuts across EPUB and PDF readers; aligned reader toolbar icons with two-tone Companion icons and completed English & Traditional Chinese labels for experimental Audio Drama badges.

## 0.2.2 · 2026-12-04

### zh
- 原生支持 Markdown 阅读：全端（iOS / Android / macOS / Windows）可直接导入与阅读 `.md` / `.markdown` 文档，支持按标题生成目录、代码块、表格、删除线、任务列表与本地相对路径图片，朗读时自动跳过代码块。
- AI 书伴防剧透升级与移动端多书 `@` 提及：书伴按实际已读范围严格隔离未读内容，支持原文证据精确高亮与按章总结；iOS 与 Android 补齐 `@` 提及多书问答、范围选择菜单与发送栏样式统一。
- 移动端自定义阅读工具栏、点击翻页与无缝连续滚动：iOS 与 Android 新增阅读器顶部工具栏自定义与单手悬浮快捷圆钮；分页阅读新增「点击翻页（左右 / 上下 / 上下左右）」设置，切换后自动展示点击区域引导；全端滚动模式支持跨多个短章连续预览与丝滑衔接，跨章不再意外弹出底栏；优化移动端排版面板单行字体栏完整展开与 Android 想法编辑体验。
- Android 系统朗读修复、Edge 粤语语音与 Fish Audio 升级：修复 Android 11+（含小米等机型）调用系统默认 TTS 引擎发音异常的问题；在中文微软 Edge 语音列表中展示粤语「雲龍」「曉曼」；全端 Fish Audio 支持最新 `s3-pro` 等模型自动发现、自定义模型与个人音色，兼容 `/v1/tts` 接口；广播剧模式标注实验性并统一离线语音说明。
- Windows 界面打磨与多端稳定性修复：Windows 统一顶部标签栏、左侧边栏与工具栏，换上彩色蓝鱼托盘图标（含朗读动画），补齐繁体提示并修复下载字体时图标闪烁；优化 macOS 远程书库头部与筛选条；修复含中文路径的 EPUB 资源与 S3 地址可能崩溃的问题。

### en
- Native Markdown reading: import and read `.md` / `.markdown` files natively across iOS, Android, macOS, and Windows with heading-based TOC, code blocks, GFM tables, strikethrough, task lists, local relative images, and automatic TTS skipping of code blocks.
- Spoiler-safe Book Companion & mobile `@` book mentions: strictly isolate unread text using verified read coverage with exact quote-evidence highlights and per-chapter summaries; brought `@` multi-book mentions, scope selector, and unified composer styling to iOS and Android.
- Customizable mobile toolbar, tap-to-turn zones & continuous scrolling: customize top reader toolbar actions and an optional one-handed thumb shortcut orb on iOS and Android; added Horizontal / Vertical / Both tap-to-turn zone settings for paginated reading with automatic tap-zone guide previews after switching; chained scrolled-mode continuous previews across short divider chapters across all platforms without popping reading bars open on seamless seams; refined the mobile typography sheet and Android thought editor.
- Android system TTS fixes, Edge Cantonese voices & Fish Audio upgrades: fixed Android 11+ (including Xiaomi) system default TTS engine binding and voice selection; surfaced Cantonese voices (WanLung and HiuMaan) in the Chinese Microsoft Edge list; upgraded Fish Audio across all platforms to support `/v1/tts`, latest model discovery (`s3-pro`, etc.), custom model IDs, and personal voices; marked Audio Drama as experimental with neutral offline voice labels.
- Windows shell polish & cross-platform reliability: unified Windows top tabs, sidebar shell, and toolbars with a full-color animated Blue Fish tray icon, completed Traditional Chinese tooltips, and stopped icon flicker during font downloads; refined the macOS remote library header and filter chips; fixed UTF-8 boundary panics on non-ASCII EPUB resource paths and S3 endpoints.

## 0.2.1 · 2026-12-03

### zh
- 蓝鱼新图标与品牌焕新：全端换上全新「蓝鱼」应用图标与关于页品牌标识。
- 直接导入 ZIP 书包：全端书架现可直接选中 ZIP 压缩包批量导入其中的电子书合集，自动去重并提示跳过项。
- macOS 远程书库浏览器：macOS 侧边栏新增 OPDS 与 WebDAV 远程书库（支持 Calibre、Kavita、Komga、坚果云、NAS），支持分类筛选、书目搜索、文件夹浏览、卡片/列表切换、下载即读与有声书文件夹串流；书架顶部升级为快捷导入按钮，点击「正在阅读」卡片正文即可直接打开书。
- EPUB 插图修复与左右边距调节：大幅改进 EPUB 插图兼容（修复部分书插图不显示、首图跨页或路径编码异常），全端排版设置新增「窄 / 适中 / 宽」左右页边距调节，并统一字重、行距与边距控件对齐、保留素纸首行缩进。
- 跨页划选、翻页提速与词典卡片稳定：iOS 与 Android 支持在分页阅读时跨页选中文字；优化 Android 翻页与排版耗时，并修复导入词典展开释义时卡片不断拉长或初帧跳动的问题。
- 笔记多行与完整 Markdown：全端笔记支持完整的 Markdown 排版（含标题、列表、表格、引用与高亮）；修复 Windows 多行笔记被截断的问题并自动修复历史换行，同时在 Windows 编辑器中加入列表回车续写与缩进。
- 离线朗读提速降噪与 Android 语音修复：加速 Apple 芯片上的 Kokoro 离线语音生成并进一步消除高频杂音，切句时立即取消旧片段合成；修复 Android 系统 TTS 音色缺失并正确识别已安装的粤语云龙（WanLung）等音色。
- S3 自定义 User-Agent 与 Windows 稳定启动：全端 S3 云同步新增可选自定义 User-Agent（兼容有 UA 白名单的网盘网关）；修复 Windows 阅读器 WebView2 初始化异常，在异常环境下自动回退恢复。

### en
- New Blue Fish icon & brand marks: refreshed the app icon and About page brand marks across all platforms.
- Import ebook collections from ZIP archives: pick a ZIP archive directly from the shelf on any platform to batch-import the books inside, with automatic deduplication and clear failure reporting.
- macOS OPDS & WebDAV remote library browser: browse and manage OPDS and WebDAV sources (Calibre, Kavita, Komga, Nextcloud, NAS) right from the macOS sidebar with category chips, search, folder breadcrumbs, card/list views, download-to-open, and audiobook folder streaming; upgraded the shelf import button and made the reading card body directly clickable.
- EPUB image fixes & adjustable side margins: fixed missing or broken EPUB illustrations (including lazy-loaded images, legacy paths, and opening-page sizing), added Narrow / Medium / Wide side margins across all platforms, aligned typography controls (hiding the column toggle on iPhone), and preserved first-line indents on plain paper.
- Cross-page selection, faster turns & steady dictionary cards: enabled cross-page text selection on iOS and Android, sped up Android page turns, and fixed expanded Android dictionary cards creeping taller or jumping on first display.
- Multiline notes & full Markdown: upgraded note rendering across all platforms to full Markdown (CommonMark, GFM, and highlights), fixed Windows multiline note truncation while auto-healing legacy line breaks, and added smart list editing on Windows.
- Faster, cleaner offline voices & Android TTS fixes: sped up Kokoro offline synthesis on Apple Silicon with stronger buzz suppression and immediate cancellation on skipped sentences; restored missing Android system TTS voices including installed WanLung.
- Custom S3 User-Agent & Windows WebView2 recovery: added an optional custom User-Agent setting for S3 cloud sync across all platforms, and hardened Windows WebView2 startup with STA initialization and automatic recovery fallbacks.

## 0.2.0 · 2026-12-02

### zh
- 仿真翻页与双页阅读：全端新增像翻纸书一样的「仿真」翻页效果，支持手指拖着翻、连点快翻；iPad 和 Android 平板、折叠屏横屏时支持双页对开阅读。
- 朗读更跟手、高亮更好看：新增「逐句朗读」模式，读完一句自动停下，点一句读一句（学外语或精读更方便）；倍速最高可调到 3 倍；新增文字变色、逐字染色、柔光底色、流光扫读、聚光专注、经典墨线 6 种朗读高亮样式，还能自选颜色并实时预览。
- 离线朗读更稳更快：加快本机离线声音的生成速度，切句时不再把上一句残音读完；修复 Android 上使用系统语音或第三方语音引擎时偶尔卡住没声音的问题。
- 繁體中文与全书简繁转换：全端界面支持繁體中文，书库里的中文书也能一键在简体和繁体之间切换阅读。
- 新增 S3 云同步：除了 iCloud、WebDAV 和 Google Drive，现在全端也能用 S3 兼容云存储同步进度、笔记和设置（默认目录统一改为 `yuyue`，避开部分网盘对中文文件夹的兼容问题）。
- 界面字体、字号、字重与配色规则：全端可以单独设置应用界面字体和 5 档文字大小，正文新增字重调节；新增文字配色规则（比如给特定人名、对话或关键词自动上色），和替换规则合在一起管理；词典完整释义默认展开并可收起。
- 划线与笔记更好用：划线后可以直接拖动首尾圆点调整选区范围，不用删了重划；书籍笔记支持随时修改和复制；Mac 与 Windows 写想法时改用更安静的专注编辑界面。
- AI 书伴更顺手：支持写一条全局提示词（固定你的提问偏好），也能在设置里查看用了多少额度。
- Android 安装包大幅瘦身：按手机芯片分别提供安装包，常见机型下载体积缩小约 70%，应用内更新会自动匹配适合你手机的版本。
- 更流畅的阅读与查词：优化翻页、书架打开、书内搜索和点词查字的速度，大部头书里点词不再卡顿。

### en
- Realistic page curl & two-page spreads: added paper-like curl page turns across all platforms (drag to peel, tap rapidly to flip faster), plus landscape two-page spreads on iPad and Android tablets and foldables.
- Step-by-sentence listening, 3x speed & 6 highlight styles: added a sentence-by-sentence read-aloud mode that pauses after each sentence until you tap the next; raised playback speed up to 3x; added 6 voice-following highlight styles (Text Color, Karaoke, Soft Fill, Sweep, Focus, Classic Line) with custom colors and live preview.
- Faster, steadier read-aloud: sped up offline voices and cut off skipped sentences immediately instead of letting old audio finish; fixed stalls when using Android system or third-party TTS engines.
- Traditional Chinese UI & book script conversion: added a full Traditional Chinese interface and one-tap Simplified/Traditional conversion across your Chinese library.
- S3 cloud sync: added S3-compatible cloud storage sync across all platforms alongside iCloud, WebDAV, and Google Drive, and standardized the default sync folder to `yuyue`.
- UI font, text size, body weight & color rules: customize the app's interface font and 5 text sizes separately from book typography, adjust body font weight, and color specific names or keywords alongside Replace Rules; dictionary full definitions now expand and collapse cleanly.
- Easier highlights & notes: drag the start and end handles to adjust any highlight without deleting it, edit and copy saved book notes, and write thoughts in a cleaner focused editor on Mac and Windows.
- Book Companion upgrades: set a global prompt for your reading style and check usage stats in Settings.
- Much smaller Android downloads: Android releases now ship per-device builds (~70% smaller for most phones), and in-app updates automatically pick the right one for your device.
- Smoother reading & faster lookups: sped up word lookups, in-book search, shelf loading, and scrolling across large books.

## 0.1.10 · 2026-11-29

### zh
- Windows 目录与章节跳转更快：跳到其他章节时不再重建目录、也不再重复套用排版，打开新章也会更快落到正文。
- 导入词典的完整释义现在可以滚动查看（iOS / Android / macOS / Windows）。

### en
- Windows table-of-contents and chapter jumps are much faster: jumping to another chapter no longer rebuilds the contents list or reapplies typography, and a new chapter opens more quickly.
- Full definitions in imported dictionaries can now be scrolled on all platforms (iOS / Android / macOS / Windows).

## 0.1.9 · 2026-11-29

### zh
- 听书播放条可手势收起成角落小圆点（iOS / Android）：iOS 仅左右横滑，圆点停在滑向的那一侧；Android 可左右滑到对应一侧，也可下滑收起并停在上次的位置；暂停时也能收起，展开时由圆点平滑回到整条。
- 朗读更连贯：全端（iOS / Android / macOS / Windows）缩短合成朗读的句间空白，iOS / macOS / Android 另缩短离线朗读间隙；iOS / Android 息屏或锁屏时继续播放，Windows 在相关设置变更后立即阻止系统休眠；并减轻 EPUB 翻页时的多余工作。
- 词典与 Android 阅读：全端改进词典导入（.mdx 与同目录样式）；Android 的 PDF 支持双指缩放，大书里点词、长按选词也不容易卡住或没反应。
- Windows 导入与阅读：滚动模式下可跨章阅读，并可设置正文宽度（默认 / 65% / 80% / 全宽）；目录跳转会落到正确的章节和锚点（含命名锚点与编码过的地址），也修了跳到其他章节后仍停在原章的问题；书架支持把书拖进去导入，也可在导入菜单里用「关联原文件…」引用原文件、不复制（默认「从文件导入…」仍会复制到书库）。

### en
- Listen bar tucks into a corner orb by gesture (iOS / Android): on iOS, only a horizontal swipe parks the orb on that side; on Android, a sideways swipe does the same, and a downward swipe tucks it to the last side used. The gesture works while paused, and the orb morphs back into the full capsule.
- Smoother read-aloud: shorter gaps between synthesized sentences on all platforms (iOS / Android / macOS / Windows), and shorter offline read-aloud gaps on iOS, macOS, and Android; playback continues on iOS and Android with the screen off or locked, and Windows applies sleep prevention immediately when that setting changes; less extra work during EPUB page turns across platforms.
- Dictionaries and Android reading: improved dictionary import (.mdx plus a same-folder stylesheet) on all platforms; Android PDFs can be pinched to zoom, and tapping or long-pressing a word in a large book is less likely to freeze or do nothing.
- Windows import and reading: scrolled mode can read across chapter boundaries, and body width can be set to Default, 65%, 80%, or Full; table-of-contents jumps land on the right chapter and anchor, including named and encoded anchors, and a later jump no longer stays on the previous chapter; books can be imported by dragging them onto the shelf, or linked in place with “Link original file…” in the import menu (the default “Import from files…” still copies into the library).

## 0.1.8 · 2026-11-27

### zh
- 翻页稳定性与启动续读：修复 Android 分页模式跨章后点击翻页卡死与连击误丢，加固 iOS 跨章预加载与点击排队；全端（iOS / Android / macOS / Windows）默认开启「启动时继续上次阅读」，退出时停留在阅读页则重启直接回到上次书籍。
- Android 离线语音与系统 TTS 优化：在线声音断网出错时改为友好提示并优先引导一键「换成离线声音」，修复点击下载系统语音无响应的问题；Kokoro 离线语音详情页补齐当前朗读来源状态与一键切换入口，并修复分角色朗读出错时的音色归因与精准恢复。
- Windows 交互修复：修复关于页签名点击绘制与弹窗按 Esc 关闭等细节问题。

### en
- Page-turn reliability & reopen-last-book: fixed Android paginated tap page turns getting stuck after chapter crossings and dropping rapid taps, hardened iOS chapter-edge preloading and tap queuing, and enabled "Continue last book on launch" by default across iOS, Android, macOS, and Windows so relaunching from a book returns directly to it.
- Android offline TTS & system voice polish: replaced raw offline network errors with friendly guidance that offers one-tap switching to a downloaded offline voice, fixed broken system TTS download navigation, added active-voice status and a one-tap switch banner on the Kokoro offline voice page, and fixed per-segment failure attribution and recovery in manual character-voice mode.
- Windows interaction fixes: fixed click-to-draw signature behavior on the About page and Esc key dismissal for modals.

## 0.1.7 · 2026-11-27

### zh
- Windows 正式版同步发布：同步至 `0.1.7` 并补齐自定义翻页音效（6 种拟真声学预设、音量调节、麦克风录音与音频导入裁剪）、阅读页与设置页 Fluent 2 界面打磨、品牌图标统一及 150+ 项英文界面补全；修复书架双击打开竞态与批量操作栏弹出导致的布局跳动。
- 书架标签记忆：全端（iOS / Android / macOS / Windows）记住上次停留的书架分类标签（书、播客、音频、收藏集等），重启后自动恢复；修复 Android 从笔记、发现或个人页切回首页时自动重置回「书」的问题，并在对应分类隐藏或删除时自动回退。
- 播客往期拉取与排序：移除 RSS 仅保留近 14 天节目的硬限制，订阅与刷新改为拉取最近 20 期并按发布时间正确倒序展示；进入单个节目视图可查看全部已拉取单集，并新增按需「加载更多往期」分批拉取更早的历史节目。
- Android 稳定性与系统语音修复：拆分自定义翻页音效弹窗组件并新增 Release 包 DEX 寄存器上限校验，避免 R8 压缩触发启动 `VerifyError`；优化 Android 切换系统默认 TTS 引擎后的热检测，并在返回页面时自动刷新音色列表。

### en
- Windows 0.1.7 release & parity: shipped Windows alongside Apple and Android with custom page-turn sounds (6 acoustic presets, volume slider, mic recording & audio import with auto-trim/normalization), Fluent 2 polish across Settings, Reader, Library, Audiobook, and Podcast views, 150+ completed English UI translations, and fixes for shelf double-click races and batch-bar layout shifts.
- Shelf tab persistence: remembered the last active Shelf sub-tab (Books, Podcasts, Audio, Collections, etc.) across app restarts on iOS, Android, macOS, and Windows, fixed Android resetting back to Books when returning from other bottom tabs, and automatically fall back when a sub-tab is promoted, hidden, or deleted.
- Podcast archive fetching & sorting: removed the 14-day hard cutoff on RSS ingestion so subscribing and refreshing keep up to 20 recent episodes sorted newest-first, showed all fetched episodes when filtering by a single show across all platforms, and added on-demand "Load older episodes" to fetch earlier back-catalog batches.
- Android release stability & system TTS refresh: split the custom page-turn sound sheet and added a release DEX register check (`< 256` registers) to guard against R8 `VerifyError` crashes, and refreshed Android system TTS voices on resume when switching OEM default TTS engines.

## 0.1.6 · 2026-11-27

### zh
- 广播剧旁白与语音修复：修复开启广播剧模式后旁白被切回系统自带声音、设置页与阅读页偏好键（`zh`/`zh-Hans`）不同步以及旧预合成片段未随旁白刷新的全端问题；扩展 Kokoro 离线音色库并彻底清除 INT8 底噪与高频蜂鸣，优化 Android 系统 TTS（三星、一加及第三方引擎）默认直连与语言匹配。
- 翻页音效与阅读细节：新增自定义翻页音效、音量调节与触觉反馈；改进广播剧对话气泡拆分与展示；统一 macOS 阅读器翻译浮窗样式，并把全端「播客」图标统一为收音机图标。
- 自定义底部导航与设置搜索：iPhone / Android 新增可视化拖拽定制底部导航（支持排序、替换、折叠进书架与隐藏）及 Android 液态玻璃底栏；macOS 设置页新增全局即时搜索（支持中文、拼音首字母与英文关键词）。

### en
- Audio drama narrator & voice fixes: fixed turning on Audio Drama mode unexpectedly switching the narrator back to a system voice, unified canonical voice preference keys across Settings and Reader, and refreshed Live casting plans before reading stale cached clips across Apple, Android, and Windows; expanded curated Kokoro offline voices to 32 while eliminating INT8 DC/carrier buzz, and improved Android OEM system TTS detection and locale matching.
- Custom page-turn sounds & reader polish: added custom page-turn audio, volume control, and haptics; refined dialogue speech bubbles and spans; aligned the macOS reader translation popover with Windows; and unified the Podcast icon across iOS, Android, and Windows to match macOS's radio icon.
- Customizable bottom navigation & macOS Settings search: added direct-manipulation bottom tab customization on iOS and Android (reorder, replace, fold into Shelf, hide) plus Android Liquid Glass tab bar support, and added instant global search (Chinese, pinyin initials, and English keywords) to macOS Settings.

## 0.1.5 · 2026-11-26

### zh
- 本机声音克隆修复：修复 Android 端在切换默认离线旁白后缺失声音克隆模型（ZipVoice）下载入口、导致录完音仍报「合成失败」的问题；在克隆、详情、选声、朗读面板与离线语音设置中全面补齐自动准备与手动下载进度条，Apple 端同步补齐引导。
- 绝不擅自换声：全端移除广播剧隐藏替换云端旁白的逻辑，取消设备发烫时自动切回系统机械音（改为放慢后台预合成并轻提示）；广播剧、角色分声、跨章语言不兼容或云端克隆异常时均停下明确告知，由用户决定重试或更换声音；修复 Apple 端跨章语言标签与后台同步导致的静默切声。
- TXT 识别与翻页体验：改进网文 TXT 行内书名/作者解析并过滤下载站广告，增强卷标、紧凑标题与纯数字章节目录识别；修复 Android 分页阅读点击翻页与跨章预加载衔接稳定性。
- Apple 书伴优化：在不支持 Apple 智能的设备上自动隐藏该项并优先选用已配置的第三方模型或展示引导配置卡片。

### en
- Local voice cloning fix: restored the missing on-device voice cloning model (ZipVoice) download triggers and inline progress bars across Android and Apple cloning, detail, voice picker, listen, and settings screens, replacing misleading synthesis failure errors with clear download status.
- Never switch voices without consent: removed hidden cloud-narrator substitution in drama mode across all platforms, stopped thermal throttling from auto-switching to system voices (throttling background pre-rendering with a gentle notice instead), and ensured drama, character, saved-voice, and ElevenLabs errors pause with clear choices rather than silently falling back; fixed Apple canonical language cache keys and mid-playback cache clears.
- TXT parsing & tap page turns: improved inline title/author parsing while filtering promo lines, broadened TXT chapter heading detection, and fixed Android paginated WebView tap page turns and cross-section settling.
- Apple Companion polish: hid unsupported Apple Intelligence options on older devices and added a clear setup card when no third-party model provider is configured.

## 0.1.4 · 2026-11-26

### zh
- 阅读快捷控制与护眼柔光：重构 Mac、iPhone / iPad 与 Android 的阅读页「更多」菜单，新增独立亮度调节与跟随系统开关、保留各自纸色偏好的「日间 / 夜间」一键切换，以及可叠加于任意纸色之上的独立「护眼柔光」暖色滤蓝光模式。
- 三态译文与 AI 书伴升级：译文支持「原文 / 双语对照 / 仅译文」三态即时切换（macOS 顶栏 `译` 升级为带图标三态菜单，并精简 `Aa` 与顶栏按钮）；AI 书伴新增快捷指令、多选保存与段落翻译。
- 翻页动效、书架样式与外观增强：全端新增「滑动 / 覆盖阴影 / 无动画」三档翻页动效及可选轻翻页音效；手机端书架新增「书脊排列」与「浅木层板」样式；Android 端补齐液态玻璃质感开关；Apple 端新增 6 款液态玻璃应用图标及年度阅读热力图。
- 同步与稳定性修复：新增 WebDAV 同步检查视图，优化离线语音就绪提示球与选词浮卡定位，并修复多项跨端朗读、字体、反馈与多语言问题。

### en
- Redesigned reader More controls & Eye-Care Warmth: rebuilt the reader `···` menu across Mac, iPhone / iPad, and Android with an independent brightness bar + Follow System switch, a Day/Night polarity toggle that preserves your `Aa` paper choices, and an independent warm blue-light Eye-Care filter.
- Three-mode translation & Book Companion upgrades: added Original / Bilingual / Translation-Only instant switching (with an icon-equipped toolbar menu on macOS and streamlined `Aa` / toolbar controls), plus Book Companion slash commands, multi-select save, and AI paragraph translation.
- Page turns, shelf styles & visual polish: added Slide / Cover (with edge shadow) / None page turns and optional turn sound; added Spine view and Light Wood Ledge shelf styles on mobile; brought Liquid Glass controls to Android; and added six Liquid Glass app icons and an annual reading heatmap on Apple.
- Sync & stability fixes: added a WebDAV sync inspector, refined the offline-voice ready orb and floating selection cards, and resolved cross-platform voice, font, feedback, and localization issues.

## 0.1.3 · 2026-11-24

### zh
- 上下滚动拉动切章：在 Mac、iPhone / iPad 与 Android 的上下滚动阅读模式下，滑到章首或章末继续上拉/下拉即可顺滑切换上一章或下一章（支持触觉反馈、纸面拉动提示，以及读至全书末尾时的读完提示），并在滚动模式下统一纵向翻章动效。
- 国内更新与下载加速：新增国内高速更新镜像（CNB），中文环境下检查更新与下载安装包将优先走国内线路，网络不可用时自动回退至 GitHub。
- Mac 与 iPhone / iPad 性能优化：修复 macOS 设置页从“外观”切到“通用”时的卡顿，将语音合成、云同步与监听文件夹扫描等耗时操作移出主线程，并优化阅读目录缓存、纸张纹理渲染、PDF 内存回收与播客阅读页滚动流畅度。
- 版本号与更新状态修复：区分版本版次与显示版本号，升级到新版本后自动清理旧的更新检查残留状态。

### en
- Pull-to-cross chapters in scrolled mode: on Mac, iPhone / iPad, and Android, pull past the top or bottom of a chapter in vertical scrolled mode to cross smoothly into the previous or next chapter (with haptic arming, edge pull cues, vertical chapter transitions, and a finished-book prompt at book end).
- Faster China update mirror: added a China mirror (CNB) for release downloads and in-app updates, prioritized automatically for mainland Chinese locales with seamless fallback to GitHub.
- Mac & iOS performance improvements: fixed stutter when switching from Appearance to General in macOS Settings, moved speech synthesis, sync, and watched-folder scanning off the main thread, and optimized reader TOC caching, paper textures, PDF memory cleanup, and podcast reading scroll smoothness.
- Update state & version display fixes: separated release edition ordinal from the display version string and cleared stale update-check state after upgrading.

## 0.1.2 · 2026-11-24

### zh
- Android 打开书籍闪退：修复 0.1.1 版本在 Android 上点击书籍（EPUB、TXT、MOBI 等，包含旧版本已导入的书籍）进入阅读时直接闪退回桌面的问题。
- 部分 MOBI 无法导入：修复含长章节、旧版编码或特殊文件头的 MOBI 书籍导入失败的问题，并补齐 Android 打开 MOBI 文件的格式识别。
- 部分 EPUB 误报 DRM：修复正文实际未加密、仅残留加密标记或仅锁定内嵌字体的 EPUB 书籍导入时被误判为“有 DRM 无法导入”的问题。
- 其他稳定性修复：同步修复多项跨端朗读与语音下载、Wi‑Fi 传书、自定义字体、应用内更新、旧版苹果系统兼容以及界面与多语言细节问题。

### en
- Android book-opening crash: fixed a 0.1.1 regression on Android that crashed back to the home screen when opening books (EPUB, TXT, MOBI, etc., including books imported in earlier versions).
- MOBI import failures: fixed import failures on MOBI files with long chapters, legacy encodings, or older header layouts, and added Android file-type associations for opening MOBI files.
- False EPUB DRM warnings: fixed unencrypted EPUBs (such as files with leftover DRM metadata or encrypted/obfuscated embedded fonts) being wrongly rejected as DRM-protected on import.
- Other stability fixes: improved cross-platform read-aloud and voice downloads, Wi‑Fi transfer, custom fonts, in-app update installation, macOS 14 / iOS 17 compatibility, and UI/localization details.

## 0.1.1 · 2026-11-24

### zh
- Intel Mac 与旧系统支持：新增 Mac Intel（`x86_64`）安装包与独立更新通道；Mac 最低系统要求下调至 macOS 14（Sonoma），iPhone / iPad 下调至 iOS / iPadOS 17。
- 朗读声音增强：Mac、iPhone / iPad 与 Android 新增免 Key 的 Microsoft Edge 在线神经朗读来源（内置 22 个精选音色）；修复 Android 正式包下本机离线语音（Kokoro / 声音卡）闪退以及部分免费在线语音不可用的问题。
- EPUB 字体与外观跟随：修复部分 EPUB 书籍因内联字体规则或错误语言标记导致切换字体不生效、以及含空格/中文名导入字体无法加载的问题；阅读纸张支持随应用深浅外观自动切换。
- 稳定性与交互修复：修复 Mac 下载本机离线语音模型时的界面卡顿，修复各端听读切句与睡眠定时音量恢复、系统声音试听、有声书播放、OPDS / WebDAV 远程书库、应用内更新安装以及多处英文界面截断问题。

### en
- Intel Mac & broader Apple OS support: added Intel (`x86_64`) Mac builds with a dedicated Sparkle feed, and lowered minimum requirements to macOS 14 (Sonoma) and iOS / iPadOS 17.
- Read-aloud voices: added a keyless Microsoft Edge neural TTS provider (22 curated voices) on Mac, iOS and Android; fixed release-build crashes for offline ONNX voices (Kokoro / voice cards) on Android and broken free online routes.
- Reliable EPUB fonts & appearance matching: fixed publisher inline font rules and mislabeled language tags overriding reader font choices, fixed URL-encoded custom font filenames, and added automatic reading-paper matching with app light/dark appearance.
- Stability & UI fixes: eliminated macOS UI freezes during offline voice downloads, and fixed playback/sleep-timer volume recovery, system voice previews, audiobook streaming, OPDS / WebDAV remote libraries, in-app update handling, and English UI truncation across platforms.

## 0.1.0 · 2026-11-23

### zh
- 第一版：在 Mac、Android、iPhone 和 iPad 上读 EPUB、PDF、TXT、MOBI / AZW3（Windows 端开发中），支持 Wi‑Fi 传书、监听文件夹和 OPDS / WebDAV 远程书库，书和笔记都留在你自己的设备上。
- 逐句听读：用本机离线声音、系统声音或你自己接的云端声音朗读，墨线一句一句跟着走、自动翻页；锁屏和耳机都能控制，听到一半拿起来看正好停在同一行。
- 播客与有声空间：支持订阅外部播客（RSS、OPML、单集链接）或导入有声书与长音频，排成可查词、可划原声切片的阅读页（有声书录音对齐、分角色朗读与书房电台等进阶能力亦在持续打磨中）。
- 书伴与外文精读：外文书支持离线查词、行间难词简注、双击整句翻译与生词本；书伴可接端侧模型、本机或局域网模型（Ollama、LM Studio 等）或自有大模型 API，默认只在已读过的部分里回答，每句都指回原文。
- 记书与导出：多样式划线、想法、今日回顾与书摘卡片；记录在读、读过、想读（纸书也能记）；支持导出到 Markdown、Obsidian、Notion、flomo、新枝、Anki、带划线的 EPUB 和阅读记录 CSV。
- 同步与快照：用 iCloud Drive 或 WebDAV 在设备之间同步进度、笔记和播客（冲突并排可自选，Google Drive 即将支持），支持整库数据快照导入导出。
- 应用内反馈：遇到问题或有建议可在书架、“我的”或菜单栏直接提交；正文与公开截图会发到 GitHub 问题板，不收集邮箱，非公开附件先在本机加密再发出。

### en
- First release: read EPUB, PDF, TXT and DRM-free MOBI / AZW3 on Mac, Android, iPhone and iPad (Windows version in development), with Wi‑Fi transfer, watched folders and OPDS / WebDAV remote libraries; your books and notes stay on your own devices.
- Sentence-by-sentence read-aloud: listen with local offline voices, system voices or a cloud voice you connect, tracked line by line with automatic page turns and lock-screen / headphone controls.
- Podcasts and audiobooks: subscribe to podcasts (RSS, OPML, episode links) or import audiobooks into readable pages where you can look up words and save audio clips (forced alignment, character voices and studio radio continue in active polish).
- Foreign reading and companion: offline dictionary lookup, interlinear glosses, sentence translation and word list; connect an on-device model, a local LAN server (Ollama, LM Studio) or your own API key for spoiler-free answers grounded strictly in what you have read.
- Notes, book tracking and export: multi-style highlights, thoughts, daily review and quote cards; track reading, read and to-read books (paper books included); export to Markdown, Obsidian, Notion, flomo, Xinzhi, Anki, highlighted EPUB and reading-log CSV.
- Sync and snapshots: sync progress, notes and podcasts across devices via iCloud Drive or WebDAV with side-by-side conflict resolution (Google Drive coming soon), plus full-library snapshot import and export.
- In-app feedback: send bug reports or suggestions right from the shelf, Me or the menu bar; text and public screenshots post to GitHub Issues without collecting email, while private attachments are encrypted on device before sending.
