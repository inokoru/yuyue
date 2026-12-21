# Reader contract

How the Rust core, the TypeScript reader (`reader/`) and the native apps talk to each other
on the reading screen.

Division of labour:
- **Core** parses the book at import and packs normalized section HTML and sentence arrays into a
  compressed single-file archive (`sections.pak`, Deflate frames with CRC-32, with transparent read
  fallback for legacy `s/<n>.html` files and LRU cache / on-demand rebuild for linked sources).
  It also assembles the full document the WebView loads.
- **Reader** (runs inside the WebView) lays the section out in pages, draws the marks that live
  inside the text (the ink line under the sentence being read, later highlights), and reports
  geometry to native. It never animates page turns and never parses books.
- **Native** owns everything that moves: page turns (iOS: the WebView's own `UIScrollView`
  with paging; Mac/Android/Windows: CSS scroll snapping inside the WebView), chapter-to-chapter
  paging, gestures, floating cards, audio.

## 1. URLs

Everything is served from one origin so relative URLs and fonts work without CORS:

| Platform | Origin |
|---|---|
| Apple | `yuyue://local` (a `WKURLSchemeHandler`) |
| Android | `https://appassets.androidplatform.net` (`shouldInterceptRequest`) |
| Windows | `https://yuyue.test` (WebView2 `WebResourceRequested`) |

| Path | Content |
|---|---|
| `/app/reader.js`, `/app/reader.css` | the reader bundle (`reader/dist/`) |
| `/book/<bookId>/s/<n>.html` | the document for section `n` (assembled by core on request) |
| `/book/<bookId>/r/<path>` | book resources (images, CSS, fonts), original paths from the EPUB |
| `/fonts/<file>` | downloaded or user-imported font files from `<library>/fonts/` |
| `/papers/<file>` | user-imported custom paper background images from `<library>/papers/` |

Inside a section document, resources are referenced relatively (`../r/OEBPS/images/x.jpg`).

## 2. The section document

```html
<!DOCTYPE html>
<html lang="zh-CN" data-yy-paper="plain" data-yy-mode="paginated" data-yy-paging="native"
      data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="1" data-yy-motion="full"
      style="--yy-fs:18px;--yy-margin:24px;--yy-top:56px;--yy-bottom:88px;--yy-cols:1">
<head>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'self' data: blob:; …">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<link rel="stylesheet" href="../r/OEBPS/style.css">      <!-- publisher CSS, may be absent -->
<link rel="stylesheet" href="/app/reader.css">           <!-- last, so it can override -->
</head>
<body> <!-- Markdown sections emit <body class="yy-md">; EPUB preserves safe body classes -->
<main id="yy-content" class="yy-section" data-section="3">
  …normalized content…
</main>
<script src="/app/reader.js"></script>
</body>
</html>
```

`<html>` attributes and custom properties (the same names are used by `yy.applySettings`).
我的纸 (a paper the reader made) is the preset it reads like in `data-yy-paper` plus its colours as
inline `--yy-p-*` properties and `color-scheme` on `<html>` (core's `paper_style`; `paperStyle` in
`applySettings`, `null` to clear them).

Typography that differs per paper (font, line height, paragraph spacing, indent, justify) has a
paper default in the reader CSS: `auto` or an absent variable means "use the paper's default".

| Name | Values | Meaning |
|---|---|---|
| `data-yy-paper` | `plain` `dark` `kami` `kaminight` `sage` `eink` | paper theme (素白、暗黑、纸本、纸本·夜、芦苇、铅纸) |
| `data-yy-texture` | `grain` `xuan` `linen` or absent | 纹理 on 我的纸 (细颗粒、宣纸、亚麻) |
| `data-yy-bg-img` | `1` or absent | custom background image active on 我的纸 (rendered per `<yy-page>` in paginated mode and on fixed `<yy-bg>` in scrolled mode; suppressed in e-ink mode) |
| `data-yy-bg-mode` | `cover` `stretch` `tile` or absent | background image fit mode (铺满 / 拉伸 / 平铺; absent = `cover`) |
| `--yy-p-bg-img` | `url(/papers/<file>)` | custom background image URL (validated safe `/papers/` or `data:image/` URL) |
| `--yy-p-bg-alpha` | `0.05`–`1` | custom background image opacity blended over `--yy-p-bg` |
| `data-yy-eink` | `0` `1` or absent | device-local 墨水屏模式: pure white/black high-contrast surface without grain, black mark lines, no animation; overrides synced paper & 我的纸 |
| `data-yy-eink-gray` | `0` `1` or absent | grayscale images/videos while `data-yy-eink="1"` (off on colour e-ink screens) |
| `data-yy-mode` | `paginated` `scrolled` | 翻页 or 滚动 |
| `data-yy-writing` | `vertical` or absent | vertical-rl writing mode (`writing-mode: vertical-rl` + single-column paginated layout along Y; native drives RTL horizontal turns) |
| `data-yy-paging` | `native` `snap` | `native`: the platform scroll view pages (iOS), so the reader must not add scroll snapping or animate scrolling. `snap`: the reader adds CSS scroll snapping and the JS page API scrolls smoothly (Mac, Android, Windows) |
| `data-yy-justify` | `auto` `0` `1` | 两端对齐 |
| `data-yy-indent` | `auto` `0` `1` | 首行缩进 2em |
| `data-yy-compress` | `0` `1` | 中文标点挤压 (applies the `pz-*` classes below) |
| `data-yy-motion` | `full` `reduced` | `reduced`: no ink-line animation (墨水屏模式, system reduced motion, 沉浸 option) |
| `data-yy-ink-style` | `text` `fill` `sweep` `focus` `line` or absent | read-aloud sentence highlight style (文字变色、底色高亮、流光扫读、聚光专注、墨线; absent = `text`) |
| `data-yy-tint` | `camel` `sage` `mist` `blush` `blue` `ink` `custom` or absent | accent ink palette override (`custom` pairs with inline `--yy-tc-*` from `tintStyle`) |
| `data-yy-step` | `1` or absent | sentence-by-sentence playback mode (`yy.setStepMode`) |
| `data-yy-kind` | `image` `boilerplate` or absent | section kind promoted from `<main data-kind="…">` on boot |
| `data-yy-ui` | `zh` `zh-Hant` `en` | UI language used for reader-generated labels (set via `yy.setUi`) |
| `--yy-read-l`, `--yy-read-d` | `#RRGGBB` | optional custom read-aloud highlight ink colour for light / dark papers |
| `--yy-read-bg-l`, `--yy-read-bg-d` | `rgba(...)` | optional custom read-aloud highlight translucent fill for light / dark papers |
| `--yy-fs` | px | font size (always set) |
| `--yy-fw` / `data-yy-fw` | `100`–`900` / `1` | optional body font weight override |
| `--yy-lh` | number | line height |
| `--yy-ps` | em | paragraph spacing (margin after a paragraph) |
| `--yy-font`, `--yy-font-en` | font stack | e.g. `var(--yy-sans)`, `var(--yy-serif)`, `var(--yy-kaiti)`, `var(--yy-wenkai)`, `var(--yy-mono)` paired with a Latin fallback for `:lang(en)`; omitted when `data-yy-font="publisher"` |
| `data-yy-font` | `1` `publisher` or absent | `1`: user typeface overrides book fonts; `publisher`: honour the EPUB's own embedded/CSS fonts (falling back to paper default only when unset); absent: paper default body font with deliberate publisher variations kept |
| `--yy-margin` | px | left/right page margin (always set) |
| `--yy-top`, `--yy-bottom` | px | top/bottom page padding, chosen by native so text clears the status bar, safe areas and floating controls (always set) |
| `--yy-cols` | `1` `2` | columns per page (2 = iPad/Mac landscape 双栏) |

## 3. Normalized content (written by core)

- **Sentences.** Every sentence is wrapped in `<span class="s" data-s="K">`, `K` = 0-based index
  within the section. A sentence that crosses inline markup is split into several fragments with
  the same `data-s`, in document order:
  `<p><span class="s" data-s="0">Hello </span><em><span class="s" data-s="0">world.</span> <span class="s" data-s="1">Next</span></em><span class="s" data-s="1"> one.</span></p>`
- **Not spoken, not part of any sentence:** `<rt>`/`<rp>`, footnote references
  (`<a class="yy-noteref">`), and the chapter meta line
  `<div class="yy-meta">读 8 分钟 · 听 12 分钟</div>` (inserted after the first heading of a
  section that starts a table-of-contents chapter).
- **Punctuation compression.** For adjacent full-width punctuation core wraps the character that
  loses half its width: `<span class="pz-r">。</span>` (drop the blank on the right — closing
  punctuation followed by more punctuation) and `<span class="pz-l">“</span>` (drop the blank on the
  left — opening punctuation preceded by an opening one). Only for Chinese/Japanese books.
- **Links.** `href` is always `#`. Internal: `data-yy-target="<section>#<anchor>"`. External:
  `data-yy-external="https://…"`.
- **Generated headings** (TXT imports): `<h2 class="yy-title">第一章 …</h2>`.
- **Markdown imports (`<body class="yy-md">`)**: parsed with CommonMark + GFM tables, strikethrough, and read-only task lists; long documents split physically (~60k/40k chars) across sections. Headings get deterministic IDs `id="md-h-<slug>"` (internal links resolve to `data-yy-target="<section>#md-h-<slug>"`). Fenced/indented code blocks render as `<pre class="yy-md-code"><code>` with verbatim line-by-line sentences recorded in `speech_skip` so TTS skips them. Tables wrap in `.yy-md-table-wrap` (horizontally scrollable), task checkboxes use `.yy-md-task` / `.yy-md-task-item`, images use `.yy-md-img-block` (with `.yy-md-img-fallback` / `.yy-md-net-img` fallbacks), and raw HTML is escaped inside `.yy-md-raw-html`.
- Element `id`s from the book are kept (anchors). Scripts, event handlers, forms and iframes are gone.

## 4. JavaScript API (native → reader)

`window.yy`:

| Call | Effect |
|---|---|
| `applySettings(s)` | `s` has the keys of §2 in camelCase (`paper`, `paperStyle`, `texture`, `bgImage`, `bgImageMode`, `bgImageOpacity`, `eink`, `einkGray`, `tint`, `tintStyle`, `inkStyle`, `inkColors`, `mode`, `writing`, `paging`, `justify`, `indent`, `compress`, `motion`, `fontSize`, `fontWeight`, `lineHeight`, `paragraphSpacing`, `font`, `margin`, `top`, `bottom`, `cols`); missing keys keep their current value, `null` means paper default. Re-lays out when geometry changes, keeps the first visible sentence in view, posts `layout` |
| `scrollToPage(p, animated)` | go to page `p`. In `native` paging always instant (native animates by itself) |
| `nextPage(animated)` / `prevPage(animated)` | returns `false` (and does nothing) at the last/first page, so native can move to the next/previous section |
| `scrollToSentence(s, animated, opts?)` | go to the page where sentence `s` starts (scrolled mode: `opts.align === 'top'` aligns to top, default `'third'` brings it to the top third); returns the page |
| `scrollToAnchor(id, animated, opts?)` | go to an element ID or named anchor (optional `opts.align` in scrolled mode) and return the page, or `-1` when missing |
| `canScrollTableAt(x, y, dx?)` | return whether a horizontally scrollable Markdown table under `(x, y)` can scroll further in direction `dx`, so native swipe gestures yield to table scroll |
| `currentPage()` / `currentSentence()` | active section's page index / first visible sentence index (or null) |
| `setContinuousNeighbors(previous, next)` | scrolled mode: mount adjacent section previews from a URL or nearest-first URL array (lazily chaining past short sections), using `null` for a missing neighbor |
| `scrollToSectionEdge(edge, carry?)` | go to the chapter's start or end. During a continuous handoff, keep `carry` CSS pixels of movement from the seam and return any remaining overflow pixels past a short chapter (`0` otherwise) |
| `setActive(s, {durationMs, elapsedMs, playing})` | draw the ink line under sentence `s`; `s = null` clears it |
| `setPlaying(playing)` | pause/resume the ink line |
| `setStepMode(on)` | toggle `data-yy-step="1"` for sentence-by-sentence playback styling |
| `setMarks(list)` | draw the section's highlights (§8): `[{id, start: {s, o}, end: {s, o}, style, note}]` |
| `setActiveMark(id, pulse?)` / `expandMarkToSentence(id)` | show draggable start/end handles on mark `id` (or clear with `null`) / expand `id` to full sentence(s) and emit `markRange` (§8) |
| `setColorLayers(list)` | render rule-based text coloring layers from core's `section_color_layers`: `[{id, light, dark, bgLight, bgDark, style, priority, spans: [{start: {s, o}, end: {s, o}}]}]` using CSS Custom Highlights (`yy-cr-*`, priority ≤ 40 so read-aloud always wins) and non-interactive `<yy-cr-fills>` backdrop boxes (`style: 'tint'`), with zero DOM mutation of book text |
| `setHits(query, current)` | mark every place `query` turns up; `current` (`{s, nth}`) gets the solid colour; returns the count. `null` clears |
| `setSource(s)` | highlight the cited source sentence `s` jumped from Book Companion; `null` clears |
| `setSourceSpan(start, end)` | highlight the exact `{s, o}` UTF-16 evidence span jumped from Book Companion and place the badge beside it; `null` clears |
| `visibleTextRanges()` | return currently visible `{start: {s, o}, end: {s, o}}[]` UTF-16 text spans in the active section viewport (excluding hidden/preview DOM, `[data-yy-occluded="1"]` occluded overlays, `<rt>`/`<rp>`, `.yy-noteref`, `<yy-tr>`, and `data-yy-tr-mode="only"`) |
| `setUi(ui)` | set reader UI language (`'zh'`, `'zh-Hant'`, or `'en'`) for reader-rendered labels |
| `setChapterSummary(state)` | mount, update, or clear (`null`) the chapter-top headnote summary card (`summary.ts`) |
| `setLookup(on, translate = on, translation = on)` / `setLooking(start, end)` | toggle word lookup on original text, double-tap sentence translation, and foreign-language `<yy-tr>` translation lookup / highlight the currently looked-up word span (including `<yy-tr>` words via optional `tr` paragraph key) |
| `wordAt(x, y?)` | return the `WordHit` at viewport `(x, y)`, or (when given a word string) its first visible occurrence on screen |
| `setFlag(first, last)` | audiobook alignment: draw an amber marker beside paragraphs spanning sentences `first..last` (`null` clears) |
| `setUnread(list, tag)` | audiobook alignment: dim sentences not spoken in the recording and show `tag` after each run (`null` clears) |
| `setVocab(words)` / `setGlosses(list)` | underline saved vocabulary words / render interlinear glosses (`[{form, gloss}]`) |
| `paragraphs()` | return paragraph metadata for paragraph-level translation |
| `setTranslations(list, only)` / `setTranslationOnly(only)` | render bilingual or translation-only paragraphs (`[{last, text, lang?}]`) and switch between bilingual / translation-only modes |
| `clearSelection()` / `select(start, end)` | drop the text selection / select a range (a tapped highlight) |
| `markRect(id)` | where a highlight is drawn on this page (`{x, y, width, height}` or null) |
| `setBubbles(lines)` | 气泡模式: `lines` = core's `section_bubbles` (`[{first, last, start, end, who, avatar, color, right}]`; `start`/`end` in characters into sentence `first`). Each quote becomes `div.yy-bq` (avatar, a name line, the bubble); narration stays a paragraph (`.yy-bn`); short narration that only says who speaks (“宝钗因笑道：”) moves into the name line. Every sentence keeps its text and `data-s` (fragments split where a quote starts or ends), so ink, marks and taps are unchanged. A quote that runs out of its paragraph stays text. `null` puts the section back as it came. Re-lays out and keeps the first visible sentence |
| `relayout()` | trigger a manual re-layout keeping the current reading anchor |

## 5. Messages (reader → native)

Posted with `window.webkit.messageHandlers.yy.postMessage(obj)` on Apple,
`window.yyNative.postMessage(JSON.stringify(obj))` on Android, and
`window.chrome.webview.postMessage(obj)` on Windows (WebView2).

The machine-readable JSON Schema is generated from `reader/src/bridge.ts` and `reader/src/settings.ts`
into `reader/schema/bridge-messages.schema.json` (`cd reader && pnpm schema:check`), with canonical
payload fixtures in `fixtures/conformance/reader-messages.json`.

| `type` | Fields | When |
|---|---|---|
| `ready` | `section`, `pageCount`, `pageWidth`, `pageHeight`, `sentencePages`, `pageFirstSentence`, `layoutGeneration?` | first layout done (after fonts) |
| `layout` | same as `ready` | any later re-layout (settings, resize, late images) |
| `visibleTextRanges` | `section`, `layoutGeneration`, `spans` (`[{start: {s, o}, end: {s, o}}]`), `confirmed?` (`boolean`) | exact visible UTF-16 text spans in the active section viewport (excluding `[data-yy-occluded="1"]`); posted immediately as `confirmed: false` on ready/re-layout/page turn/settled scroll, and again with `confirmed: true` only after 1 second of uninterrupted foreground dwell (native shells record read coverage only when `confirmed === true`) |
| `tap` | `x`, `y`, `width`, `height`, `sentence` (index or null), `link` (`{target, note?}` or `{external}` or null), `mark` (highlight id or null), `word` (`WordHit` or null) | a tap that was not part of a scroll |
| `doubleTap` | `sentence` (index or null), `x`, `y` | double tap on a sentence (e.g. translate) |
| `context` | `sentence`, `offset`, `x`, `y` | right-click / long-press before context menu opens |
| `selection` | `start`, `end` (`{s, o}`), `text`, `rect` (the selected lines on this page, viewport coordinates); all null when the selection goes away | text selected, after the mouse or finger lets go |
| `markDrag` | `id`, `dragging` (boolean) | active highlight boundary handle drag starts or ends |
| `markRange` | `id`, `start`, `end` (`{s, o}`), `text`, `rect` | highlight boundary drag finishes or `expandMarkToSentence` expands the range |
| `activePage` | `sentence`, `page` | the ink line starts, or enters a new page partway through a long sentence; native turns the page if it is following playback |
| `bubble` | `line`, `choice` (string or null), `x`, `y` | bubble avatar/name clicked in 气泡模式 |
| `page` | `page` | the visible page changed in snap paging or a touch selection handle turned the page in native paging |
| `scroll` | `sentence`, `progress` (0–1 within the section) | scrolled mode: first visible sentence changed (throttled) |
| `continuousEdge` | `deltaY` (`-1` or `1`), `offset` (CSS px past boundary) | scrolled mode: viewport crossed into the previous (`-1`) or next (`1`) neighbor section seam (all platforms) |
| `chapterSummary` | `section`, `action` (`'generate' \| 'regenerate' \| 'delete' \| 'collapse' \| 'expand' \| 'hideAll' \| 'cancel'`) | user tapped a chapter-top summary headnote action |
| `log` | `level`, `message` | debugging; native forwards to its log |

- `sentencePages[s]`: page where sentence `s` starts.
- `pageFirstSentence[p]`: first sentence visible on page `p` (may have started on `p-1`); `-1` if
  the page has no text.

## 6. Page geometry (paginated mode)

- Page width `W` = `window.innerWidth` in whole CSS pixels; page `p` starts at `scrollX = p * W`.
- CSS columns on the root element: column gap `2·margin`, left/right padding `margin`, column width
  `W / cols − 2·margin`. Then every page is exactly `W` wide (with two columns the gutter between
  them is also `2·margin`) and the scroll width is `pageCount · W`. Engines differ on whether the
  trailing padding counts toward scroll width; the reader must make it exact (e.g. a spacer) so
  native paging never ends on a half page. Top/bottom padding are `--yy-top`/`--yy-bottom`.
- Nothing may straddle two pages horizontally; images are limited to one column.
- The document never scrolls vertically in paginated mode.

## 7. Read-aloud highlight (朗读高亮)

Controlled by `data-yy-ink-style` and optional `--yy-read-l`/`--yy-read-d`/`--yy-read-bg-l`/`--yy-read-bg-d`
(resolved by core's `resolve_color_pair`, automatically adapting to light, dark, and e-ink papers).
**Universal rule ("读到哪里，高亮就在哪里"):** every highlight style and every reading layout mode
(`paginated`, `scrolled`, `bubbles`, `bilingual`, `translation-only`, and native PDF readers) strictly
advances in lockstep with the actual audio playback head—never pre-lighting unspoken text ahead of the voice:

- `text` (default, 文字变色): progressively colors spoken characters `[0 .. spokenOffset]` via `::highlight(yy-read-text)` (`priority = 50`, vivid cobalt `#1F5CC4` / `#7BB6FA` by default, overriding coloring rules cleanly with zero underline, background block, or layout shift).
- `fill` (底色高亮): 3px rounded highlighter bars in paper-tuned warm yellow (`#FBE7A0` plain, `#EFE3B8` kami, `#F3E3A4` sage, `rgba(233,210,140,0.24)` kaminight, `rgba(251,231,160,0.26)` dark when unset) growing smoothly behind spoken words (`scaleX(0 -> 1)` inside an un-squashed `3px` clip) while keeping book ink crisp.
- `sweep` (流光扫读): luminous leading-edge warm gradient wash sweeping smoothly across spoken words (`scaleX(0 -> 1)`) with zero pre-highlight ahead of the voice.
- `focus` (聚光专注): gently dims surrounding sentences (`opacity: 0.34`) while growing the focus halo (and custom spoken text color when set) progressively along the active sentence.
- `line` (墨线): a 2px rounded line in `--yy-ink-fg` (`--yy-p-accent` when unset) under the sentence being read, growing fragment by fragment over the sentence's audio duration.

`setPlaying(false)` freezes progress (`text` / `fill` / `sweep` / `focus` / `line`) right where the voice stopped. With `data-yy-motion="reduced"` or `data-yy-eink="1"`
progress draws statically at full length (墨水屏模式 uses `#000000`) to avoid per-character display refresh. `yy-word` (`priority = 60`)
adds subtle word underline in `line` mode when word timings are available without drawing full-line background blocks.

## 8. Highlights and search hits

A place in the text is `{s, o}`: sentence `s` and the UTF-16 offset into the sentence's text,
counted over its fragments' text nodes in document order, leaving out ruby readings (`rt`, `rp`)
and note markers (`.yy-noteref`). Core stores highlights in these terms and never looks inside.

Line-style highlights and search hits are drawn with the CSS Custom Highlight API
(`::highlight(yy-wave)`, `yy-underline`, `yy-dotted`, `yy-hit`, `yy-hit-now`), while background-fill
highlights (`yy-yellow`, `yy-blue`, `yy-pink`) are rendered as non-interactive overlays inside
`yy-fills` so they never shift layout. Colours follow the paper (`--yy-mk-*`).

Calling `yy.setActiveMark(id, pulse?)` places draggable start/end handles (`yy-handles`) at the
mark's first and last line boxes; dragging emits `markDrag` and commits via `markRange`.
`yy.expandMarkToSentence(id)` expands the highlight to cover its full sentence(s) and emits `markRange`.
