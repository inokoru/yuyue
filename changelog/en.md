# Changelog (English)

## [0.3.1](https://github.com/inokoru/yuyue/compare/v0.3.0...v0.3.1) - 2026-12-19

0.3.1 accelerates page turns and large-library browsing across all four platforms, adds fine spacing and independent page margins, PDF horizontal two-page spreads, custom inline gloss styling, and notes-aware Book Companion answers.

### What's New

- **Fine spacing & independent margins**: Fine-tune line, paragraph, and letter spacing plus individual top/bottom/left/right margins, with hold-to-compare against the original layout (Typeset → Spacing & Margins).
- **PDF horizontal paging & two-page spreads**: Read PDFs horizontally or side-by-side in two-page spread mode on wider screens (PDF Reader → Typeset).
- **Custom inline gloss style & lookup voice**: Style difficult-word glosses with 5 presets, a 70%–160% continuous size slider, and custom colors; lookup audio follows your reading voice by default or uses a dedicated previewable voice (Settings → Foreign Reading).
- **Notes-aware Book Companion**: Book Companion can now search your spoiler-safe highlights and thoughts, with a toggle to turn it off anytime (Book Companion header).
- **Book comments & swapped tap-to-turn**: Edit per-book comments on all platforms, and swap left/right tap-to-turn zones for comfortable one-handed reading (Settings → Reading → Swap Left/Right Tap).

### Improvements

- **Faster page turns & library loading**: Eliminated continuous-scroll chapter-crossing flashes, horizontal paging stutter in English books, and post-turn bounce while speeding up core queries, page caches, and large library lists.
- **Smarter TXT encoding & chaptering**: Rebuilt TXT chapter detection with rule presets, removed passive doubt banners, and kept dash-attributed lines on their own paragraph.
- **Optical bold for single-weight Songti fonts**: Synthesizes optical bold weight for single-weight Songti fonts so headings and body text separate cleanly.
- **Drag-and-drop & narrow chrome** (Windows): Redesigned the drag-and-drop import stage and adapted the reader top bar for narrow windows.
- **Unified mix-with-others & quieter break reminders**: Standardized background audio mixing across all four platforms and streamlined reading-break prompts.

### Fixes

- **E-ink flash & blank-page recovery** (Android): Fixed half-page flashes on instant e-ink page turns, and added Google Drive browser OAuth fallback, resilient system TTS, encrypted PDF highlighting, and blank-page recovery.
- **Background ASR crash & sync fixes** (iOS): Fixed background watchdog crashes during offline speech recognition, plus iCloud folder permission handling, PDF progress sync, and menu checkmark alignment.
- **Click swallowing & CJK bold weight** (Windows): Fixed WebView2 swallowing clicks after switching virtual desktops and uneven CJK bold weights in Book Companion.
- **Voice-source controls & update range** (macOS): Restored macOS voice-source configuration controls and fixed the version range shown in update prompts.
- **Normal-mode page display toggles**: Fixed the status-bar visibility toggle in normal reading mode and decoupled footer, hairline, and chapter-meta controls from Immersive mode.

## [0.3.0](https://github.com/inokoru/yuyue/compare/v0.2.5...v0.3.0) - 2026-12-13

0.3.0 introduces floating Desktop Book-Lyrics, on-device 14-language speech recognition with redesigned shadowing practice, vertical reading, custom accent colors, and Google Drive cloud sync.

### What's New

- **Floating Desktop Book-Lyrics**: Follow read-aloud captions over your desktop or other apps across all four platforms, with backdrop presets, custom colors, background images, and opacity controls.
- **Offline 14-language ASR & redesigned shadowing**: Transcribe and generate subtitles locally without an internet connection; practice shadowing with side-by-side translations, synced audio progress, word drills, and original-vs-recording playback.
- **Vertical reading & PDF landscape**: Read vertical CJK books with right-to-left paging, and view PDFs in landscape and page-fit modes.
- **Custom accent colors & sleep timer**: Pick a global app accent color synced across reader controls, plus a unified sleep timer and reading-break reminder.
- **Google Drive cloud sync**: Officially enabled Google Drive sync across all four platforms for reading progress, notes, and settings.

### Improvements

- **Mobile playback capsule & volume popover**: Redesigned the mobile playback capsule for easier one-handed control and tucked audiobook volume into a cleaner popover.
- **Smarter lookup & Fish Audio browser**: Added quick web-search links, multi-engine translation, CJK bracket footnote popups, and ruby-skipping selection; Fish Audio now supports browsing, search, and lookup by voice ID.
- **Smoother paging & background sync**: Reduced stutters during page turns, view switches, and background sync.

### Fixes

- **Cross-platform interaction & launch fixes**: Fixed Android swipe recovery after unlocking, iOS file import and TXT sharing issues, macOS blank pages and duplicate launch windows, and Windows caption opacity and styling.

## [0.2.5](https://github.com/inokoru/yuyue/compare/v0.2.4...v0.2.5) - 2026-12-08

0.2.5 brings custom reading paper background images, calibrated whole-book page counts, PDF auto-crop margins, bookshelf list view across all platforms, and event-driven cloud sync.

### What's New

- **Custom reading paper backgrounds**: Import local images into My Paper on all platforms with dominant-color adaptation, cover/stretch/tile fit modes, and opacity control; aligned macOS TypesetCard to a 5-column grid with a `+ New` tile.
- **Calibrated whole-book page counts & footer switcher**: Show stable total book pages across the reading footer, top bar, and TOC header with a 3-mode switcher (Pages / Chapter / Left).
- **PDF auto-crop & mobile PDF parity**: Added automatic white-margin cropping on all platforms; brought in-PDF search and segmented TOC/Notes to iOS, and bookmarks, search, draggable selection, 6-style highlights, thoughts, and undo to Android.
- **Bookshelf list view** (macOS / iOS / Android): Added List View to match Windows, unified semantic-green multi-select checkmarks, and upgraded remote library error screens.
- **Persistent notes index & layout cache split**: Wired a persistent SQLite notes index with manual Rebuild Index and separated clearable Layout Cache from book storage sizes.

### Improvements

- **Event-driven sync & audiobook parity**: Switched to event-driven sync to reduce WebDAV polling; added synced audiobook timeline readback on Windows, step-mode sync and smart TTS rewind on Android/Windows, and unsure-alignment flags on Apple.
- **Window placement & visual polish**: Persisted Windows window size, position, DPI state, and Mini Player placement; fit inline rare-character glyphs to line height; unified macOS glass selection capsules and zero-shift toggles.

### Fixes

- **Import, layout & rendering fixes**: Fixed EPUB colon paths, `<body>` TOC anchors, unmatched Chinese book marks in TXT titles, and self-healing section caches; fixed macOS 26+ card corner clipping and e-ink custom paper preview resets.

## [0.2.4](https://github.com/inokoru/yuyue/compare/v0.2.3...v0.2.4) - 2026-12-07

0.2.4 adds embedded EPUB publisher fonts, multi-keyword color rules, desktop floating reader capsules and detached Companion windows, 150% loudness boost, and local folder/ZIP linking.

### What's New

- **Embedded publisher fonts & color rules**: Render embedded EPUB publisher fonts, auto-color multiple keywords, color selected text in one tap, and switch word lookups seamlessly.
- **Floating reader capsule & detached Companion** (macOS / Windows): Added an auto-hiding floating reader capsule and detached Book Companion window, plus a refreshed Windows tab strip and remote library dialog.
- **Per-book loudness boost & live podcast subtitles**: Adjust per-book volume with up to 150% loudness boost and follow live podcast subtitles alongside text.
- **Folder/ZIP linking & recently deleted restore**: Link local folders and ZIP collections, manage caches, restore recently deleted books, and control mobile cellular sync.

### Improvements

- **Refreshed shelf tags & batch notes**: Upgraded reading status tags on macOS and mobile, and added Notes multi-select, desktop marquee selection, and mobile batch Add to Collection.
- **Faster reading & large libraries**: Improved page turns, scrolling, and large-library loading across all platforms.

## [0.2.3](https://github.com/inokoru/yuyue/compare/v0.2.2...v0.2.3) - 2026-12-05

0.2.3 speeds up book opening without interrupting background audio, upgrades Android cross-device progress sync and in-place footnotes, and resolves Windows scaling and highlight crashes.

### What's New

- **Cross-device progress sync upgrades** (Android): Show live progress prompts from other devices inside EPUB/TXT, PDF, and audiobook readers; display each device's last-read book, percentage, and timestamp in the sync list with automatic foreground/exit syncing.
- **In-place footnote cards** (Android): Tap EPUB footnotes to open an in-place card without reloading the chapter.
- **Highlight cancel & keyboard shortcuts** (Windows): Added cancel/toggle-off actions, right-click editing, undo banners, and `Ctrl+Z` / `Delete` shortcuts across EPUB and PDF readers.

### Improvements

- **Faster book opening & uninterrupted audio**: Shortened blank opening waits (reusing warmed readers on iOS) with a subtle page-turn indicator; opening a book no longer interrupts background audio or auto-plays audiobooks, and embedded media waits for a manual tap.
- **Two-tone Companion icons & localization** (Windows): Aligned toolbar icons with two-tone Companion marks and completed EN/zh-Hant experimental Audio Drama labels.

### Fixes

- **Cold-launch restore & WebView hardening** (Android): Fixed restoring the last-read book after cold launch or process recreation, hardened paginated rendering across chapters, and improved WebDAV and Google Drive sync reliability.
- **Scaling truncation & Notes crash** (Windows): Fixed clipped selection card buttons at larger text scales and a layout cycle crash when opening Notes with wavy, underline, or dotted highlights.

## [0.2.2](https://github.com/inokoru/yuyue/compare/v0.2.1...v0.2.2) - 2026-12-04

0.2.2 adds native Markdown reading, customizable mobile reader toolbars, stricter spoiler-safe Book Companion with mobile `@` book mentions, Edge Cantonese voices, and upgraded Fish Audio support.

### What's New

- **Native Markdown reading**: Import and read `.md` / `.markdown` across all four platforms with heading TOCs, code blocks, tables, strikethrough, task lists, local relative images, and automatic TTS code skipping.
- **Customizable reader toolbar & tap zones** (iOS / Android): Customize top reader actions and an optional one-handed thumb orb; choose Horizontal, Vertical, or Both tap-to-turn zones with automatic preview guides.
- **Spoiler-safe Companion & mobile `@` mentions**: Isolate unread text using verified read coverage with exact quote-evidence highlights and chapter summaries, plus `@` multi-book mentions on mobile.
- **Fish Audio upgrades & Edge Cantonese voices**: Support `/v1/tts`, automatic `s3-pro` model discovery, custom models, and personal voices on Fish Audio; surface Cantonese voices (WanLung and HiuMaan) in Microsoft Edge.

### Improvements

- **Seamless continuous scrolling & shell polish**: Chain scrolled-mode previews across short divider chapters without popping chrome open; unified the Windows top bar, sidebar, and animated Blue Fish tray icon; refined mobile typography, Android thought editing, and the macOS remote library header.

### Fixes

- **Android system TTS & path crash fixes**: Fixed Android 11+ (including Xiaomi) default TTS engine binding; fixed UTF-8 boundary crashes on non-ASCII EPUB paths and S3 endpoints; stopped Windows font-download icon flicker and completed Traditional Chinese tooltips.

## [0.2.1](https://github.com/inokoru/yuyue/compare/v0.2.0...v0.2.1) - 2026-12-03

0.2.1 introduces the new Blue Fish icon, direct ZIP ebook collection imports, a macOS OPDS/WebDAV remote library browser, adjustable side margins, full Markdown notes, and cleaner offline voices.

### What's New

- **New Blue Fish icon & brand marks**: Refreshed the app icon and About brand marks across all platforms.
- **Direct ZIP collection imports**: Pick a ZIP archive from the shelf to batch-import ebooks with automatic deduplication and skipped-item summaries.
- **OPDS & WebDAV remote library browser** (macOS): Browse Calibre, Kavita, Komga, Nextcloud, and NAS sources from the sidebar with search, filters, card/list views, download-to-open, and audiobook streaming.
- **Side margins & cross-page selection**: Added Narrow / Medium / Wide side margins across all platforms and cross-page text selection on iOS and Android.
- **Full Markdown notes & custom S3 User-Agent**: Render headings, lists, tables, quotes, and highlights in notes across all platforms, and configure an optional custom User-Agent for S3 sync.

### Improvements

- **Faster offline voices & smoother turns**: Sped up Kokoro synthesis on Apple Silicon with stronger buzz suppression and immediate cancellation on skipped sentences; sped up Android page turns and made the macOS Reading card body directly clickable.

### Fixes

- **EPUB images, multiline notes & startup recovery**: Fixed missing or oversized EPUB illustrations and encoded paths; restored missing Android system TTS voices and fixed dictionary card height jumps; fixed Windows multiline note truncation (auto-healing legacy breaks with smart list editing) and hardened WebView2 startup recovery.

## [0.2.0](https://github.com/inokoru/yuyue/compare/v0.1.10...v0.2.0) - 2026-12-02

0.2.0 is a major release featuring realistic page-curl turns, step-by-sentence read-aloud with 6 highlight styles, Traditional Chinese UI and script conversion, S3 cloud sync, color rules, and ~70% smaller Android downloads.

### What's New

- **Realistic page curl & tablet two-page spreads**: Drag or tap rapidly to peel pages like paper on all platforms, with landscape two-page spreads on iPad and Android tablets/foldables.
- **Step-by-sentence listening, 3x speed & 6 highlight styles**: Pause automatically after each sentence until tapped, listen up to 3x speed, and choose from 6 customizable highlight styles with live preview.
- **Traditional Chinese UI & script conversion**: Added a full Traditional Chinese interface and one-tap Simplified/Traditional conversion across your Chinese library.
- **S3 cloud sync & text color rules**: Added S3-compatible sync (standardized on the `yuyue` folder), keyword/character color rules, custom UI fonts, 5 UI text sizes, and body font-weight control.
- **Draggable highlight handles & global Companion prompt**: Drag highlight endpoints to resize selections, edit/copy notes in a focused desktop editor, and set a global Companion prompt with usage stats.

### Improvements

- **Per-ABI Android builds (~70% smaller)**: Shipped architecture-specific APKs with automatic ABI matching during in-app updates.
- **Faster lookups & immediate voice cutoff**: Sped up offline synthesis with instant cancellation on skipped sentences, accelerated search and word lookups in long books, and expanded full dictionary definitions cleanly.

### Fixes

- **Android system & third-party TTS stalls** (Android): Fixed intermittent audio stalls when reading aloud with Android system or third-party TTS engines.

## [0.1.10](https://github.com/inokoru/yuyue/compare/v0.1.9...v0.1.10) - 2026-11-29

0.1.10 speeds up Windows chapter navigation and enables scrolling for long definitions in imported dictionaries across all platforms.

### Improvements

- **Faster TOC & chapter jumps** (Windows): Jumping chapters no longer rebuilds the table of contents or reapplies typography, opening the target text faster.
- **Scrollable imported dictionary definitions**: Scroll through full definitions in imported dictionaries on iOS, Android, macOS, and Windows.

## [0.1.9](https://github.com/inokoru/yuyue/compare/v0.1.8...v0.1.9) - 2026-11-29

0.1.9 adds swipe-to-tuck playback orbs on mobile, tightens sentence gaps during read-aloud, and brings cross-chapter scrolling, drag-and-drop import, and in-place file linking to Windows.

### What's New

- **Swipe-to-tuck listen orb** (iOS / Android): Swipe the playback capsule sideways on iOS (or sideways/downward on Android) to tuck it into a corner orb—even while paused—and tap to expand smoothly.
- **Cross-chapter scroll & file linking** (Windows): Read continuously across chapters with adjustable body width (Default / 65% / 80% / Full), drag books onto the shelf, or link original files in place without copying.
- **Pinch-to-zoom PDFs** (Android): Zoom PDF pages smoothly with a two-finger pinch gesture.

### Improvements

- **Tighter read-aloud pacing & background playback**: Shortened inter-sentence gaps across platforms; kept playback alive when iOS/Android screens lock, applied Windows sleep prevention immediately, and trimmed extra work during EPUB turns.
- **Dictionary import & large-book responsiveness**: Improved `.mdx` dictionary and same-folder stylesheet imports and reduced tap/long-press stalls in long Android books.

### Fixes

- **TOC anchor navigation** (Windows): Fixed named and URL-encoded anchor jumps and an issue where a later jump stayed on the previous chapter.

## [0.1.8](https://github.com/inokoru/yuyue/compare/v0.1.7...v0.1.8) - 2026-11-27

0.1.8 enables reopening your last book on launch by default, hardens mobile paginated chapter crossings, and improves Android offline voice fallback guidance.

### Improvements

- **Continue last book on launch**: Enabled by default on all platforms so relaunching after leaving a book returns directly to your reading page.
- **Offline voice fallback guidance** (Android): Replaced raw network errors with friendly prompts to switch to a downloaded offline voice in one tap, and added active-voice status to the Kokoro detail screen.

### Fixes

- **Chapter-crossing tap turns** (iOS / Android): Fixed Android paginated taps stalling after crossing chapters or dropping rapid taps, and hardened iOS chapter-edge preloading and tap queuing.
- **System TTS downloads & character recovery** (Android): Fixed broken system TTS download navigation and improved per-segment error recovery in manual character-voice mode.
- **About signature & Esc modal close** (Windows): Fixed click-to-draw signature behavior on the About page and Esc key dismissal for modals.

## [0.1.7](https://github.com/inokoru/yuyue/compare/v0.1.6...v0.1.7) - 2026-11-27

0.1.7 brings Windows to full release parity with custom page-turn sounds, adds cross-platform shelf tab persistence, and unlocks older podcast archive loading.

### What's New

- **Windows 0.1.7 parity & page-turn sounds** (Windows): Shipped custom page-turn audio (6 presets, volume, mic recording, and trimmed audio import), Fluent 2 UI polish, and 150+ English UI translations.
- **Shelf tab persistence**: Remember your last active Shelf tab (Books, Podcasts, Audio, Collections) across restarts on all platforms, with automatic fallback if a tab is hidden or deleted.
- **Podcast back-catalog loading**: Removed the 14-day RSS cutoff to keep the 20 latest episodes sorted newest-first, plus on-demand "Load older episodes" paging.

### Fixes

- **Release DEX safety & system TTS refresh** (Android): Split the page-turn sound sheet with a `< 256` DEX register gate to prevent R8 startup crashes, refreshed system TTS voices on resume, and stopped returning to Home from resetting the shelf tab.
- **Shelf double-click race & layout shift** (Windows): Fixed shelf double-click races and batch-bar layout jumps.

## [0.1.6](https://github.com/inokoru/yuyue/compare/v0.1.5...v0.1.6) - 2026-11-27

0.1.6 adds custom page-turn sounds, customizable mobile bottom navigation, macOS Settings search, 32 buzz-free Kokoro offline voices, and fixes for Audio Drama narrator switching.

### What's New

- **Custom page-turn sounds & haptics**: Added custom page-turn audio, volume controls, and tactile feedback.
- **Customizable bottom navigation** (iOS / Android): Reorder, replace, fold into Shelf, or hide bottom tabs via drag-and-drop; added Android Liquid Glass tab bar styling.
- **Global Settings search** (macOS): Search settings instantly using Chinese, pinyin initials, or English keywords.

### Improvements

- **32 clean offline voices & OEM TTS matching**: Expanded Kokoro offline voices to 32 while eliminating INT8 DC/carrier buzz, and improved Android OEM system TTS detection and locale matching.
- **Dialogue bubbles, popovers & icons**: Refined Audio Drama speech bubbles, aligned the macOS translation popover with Windows, and unified the Podcast radio icon across platforms.

### Fixes

- **Audio Drama narrator switching**: Fixed enabling Audio Drama unexpectedly switching the narrator to a system voice, unified Settings/Reader voice keys, and invalidated stale cached clips.

## [0.1.5](https://github.com/inokoru/yuyue/compare/v0.1.4...v0.1.5) - 2026-11-26

0.1.5 guarantees Yuyue never silently switches your voice, restores missing on-device voice cloning downloads, and strengthens TXT chapter parsing and Android tap turns.

### Improvements

- **Never switch voices without consent**: Removed hidden cloud-narrator substitution and thermal auto-fallback to robotic system voices (throttling background synthesis with a gentle notice instead); errors now pause with clear retry or voice-switch choices.
- **Smarter TXT parsing**: Improved inline title/author detection while filtering promo lines and broadened volume, compact, and numeric chapter headings.
- **Unsupported Apple Intelligence guidance** (macOS / iOS): Hid unavailable Apple Intelligence controls on older devices and surfaced third-party provider setup cards.

### Fixes

- **Local voice cloning downloads** (Android / Apple): Restored ZipVoice model download triggers and progress bars across cloning, picker, listen, and settings screens instead of showing misleading synthesis errors.
- **Cross-chapter voice switches & tap turns**: Fixed Apple canonical language keys and background cache clears that silently changed voices, plus Android paginated tap-turn stability.

## [0.1.4](https://github.com/inokoru/yuyue/compare/v0.1.3...v0.1.4) - 2026-11-26

0.1.4 redesigns the reader More menu with independent brightness and Eye-Care Warmth, adds three-mode translation, three page-turn animations, mobile Spine shelves, and six Liquid Glass Apple icons.

### What's New

- **Redesigned More menu & Eye-Care Warmth** (macOS / iOS / Android): Added independent brightness with Follow System, a Day/Night switch that preserves your paper choices, and an overlayable warm Eye-Care filter.
- **Three-mode translation & Companion tools**: Switch instantly between Original, Bilingual, and Translation-Only, plus Book Companion slash commands, multi-select save, and paragraph translation.
- **Page-turn animations & shelf styles**: Added Slide, Cover (with shadow), and None transitions plus turn audio; added Spine and Light Wood Ledge shelves on mobile, Liquid Glass controls on Android, and six Liquid Glass icons plus a reading heatmap on Apple.
- **WebDAV sync inspector**: Added a dedicated WebDAV sync check view to inspect sync state cleanly.

### Fixes

- **Voice, font & card polish**: Refined the offline-voice ready orb and floating selection card placement, and resolved cross-platform voice, font, feedback, and localization bugs.

## [0.1.3](https://github.com/inokoru/yuyue/compare/v0.1.2...v0.1.3) - 2026-11-24

0.1.3 adds pull-to-cross chapters in scrolled mode, a fast China update mirror (CNB), and major main-thread performance improvements on Mac and iOS.

### What's New

- **Pull-to-cross chapters** (macOS / iOS / Android): Pull past the top or bottom of a chapter in scrolled mode to cross smoothly into the next or previous chapter with haptics, edge cues, and a finished-book prompt.
- **China update mirror (CNB)**: Prioritizes a fast China mirror for updates and downloads in mainland Chinese locales, falling back automatically to GitHub.

### Improvements

- **Off-main-thread performance** (macOS / iOS): Fixed macOS Settings tab stutters, moved speech synthesis, sync, and watched-folder scans off the main thread, and optimized TOC caching, paper textures, PDF memory, and podcast scrolling.

### Fixes

- **Release edition & stale update state**: Separated release edition numbers from display versions and cleared stale update-check state after upgrading.

## [0.1.2](https://github.com/inokoru/yuyue/compare/v0.1.1...v0.1.2) - 2026-11-24

0.1.2 is an urgent stability release fixing the 0.1.1 Android crash on opening books, MOBI import failures, and false EPUB DRM rejections.

### Fixes

- **Book-opening crash** (Android): Fixed a 0.1.1 regression that crashed back to the home screen when opening any book (EPUB, TXT, MOBI, including previously imported books).
- **MOBI import failures**: Fixed imports for MOBI files with long chapters, legacy encodings, or older headers, and added Android file-type associations for MOBI.
- **False EPUB DRM warnings**: Stopped rejecting unencrypted EPUBs that only contain leftover DRM metadata or obfuscated embedded fonts.
- **Cross-platform stability & compatibility**: Fixed read-aloud voice downloads, Wi‑Fi transfer, custom fonts, in-app updates, macOS 14 / iOS 17 compatibility, and localization details.

## [0.1.1](https://github.com/inokoru/yuyue/compare/v0.1.0...v0.1.1) - 2026-11-24

0.1.1 adds Intel Mac and macOS 14 / iOS 17 support, keyless Microsoft Edge neural voices, and fixes for EPUB font overrides and Android offline voice crashes.

### What's New

- **Intel Mac & broader Apple OS support** (macOS / iOS): Added Intel (`x86_64`) Mac builds with a dedicated Sparkle feed and lowered requirements to macOS 14 and iOS / iPadOS 17.
- **Microsoft Edge neural voices** (macOS / iOS / Android): Built in 22 curated keyless neural voices ready out of the box.
- **Auto-matching reading paper**: Reading paper automatically follows your app's light or dark appearance.

### Fixes

- **EPUB font overrides & custom font loading**: Fixed publisher inline font rules, mislabeled language tags, and custom font filenames containing spaces or CJK characters.
- **Offline voice crashes & download freezes**: Fixed Android release-build crashes for Kokoro/voice-card offline TTS and broken free routes; eliminated macOS UI freezes during offline voice downloads and fixed sleep-timer volume recovery, remote libraries, and English UI truncation.

## 0.1.0 - 2026-11-23

First public release of Yuyue: a local-first cross-platform reader and listener for ebooks, audiobooks, and podcasts on Mac, Android, iPhone, and iPad (Windows in development).

### What's New

- **Local multi-format library & imports**: Read EPUB, PDF, TXT, and DRM-free MOBI / AZW3 with Wi‑Fi transfer, watched folders, and OPDS / WebDAV remote libraries—your books and notes stay on your devices.
- **Sentence-by-sentence listening**: Listen with local offline voices, system voices, or your own cloud voices with ink-line tracking, auto page turns, and lock-screen/headphone controls.
- **Podcasts & audiobooks**: Subscribe to podcasts (RSS, OPML, episode links) or import audiobooks into readable pages with word lookup and audio highlight clips.
- **Foreign reading & spoiler-free Companion**: Offline dictionary lookup, inline glosses, double-tap sentence translation, and word lists; connect on-device, LAN (Ollama / LM Studio), or cloud AI models grounded strictly in what you have already read.
- **Highlights, tracking & exports**: Multi-style highlights, thoughts, daily review, quote cards, and paper-book tracking, with exports to Markdown, Obsidian, Notion, flomo, Xinzhi, Anki, highlighted EPUB, and CSV.
- **Sync, snapshots & encrypted feedback**: Sync via iCloud Drive or WebDAV with side-by-side conflict resolution, import/export full snapshots, and send in-app feedback to GitHub Issues with on-device encryption for private attachments.
