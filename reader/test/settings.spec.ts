// yy.applySettings (contract §4): attributes and defaults, and keeping the reading position
// through relayouts (settings, resize, mode switches).
import type { Page } from '@playwright/test';
import { test, expect, open, checkPaginated, clearMessages, waitMessages, messages } from './util';

/** The reading position of the current page, as native saves it: the first sentence that starts on
 *  the page (the first sentence on it when none starts there, a long one filling it). Remembers the
 *  first character of that sentence as window.__a. A relayout may move the tail of the sentence
 *  before off the page; the sentence itself must stay, on the page sentencePages names for it. */
function markPosition(page: Page): Promise<{ s: number; text: string }> {
  return page.evaluate(() => {
    const y = (window as any).yy;
    const g = y.geometry();
    const p = y.currentPage();
    let s = -1;
    // The first sentence whose page is p (parts are exclusive: they start on the page of their
    // first character).
    for (let i = g.pageFirstSentence[p]; i >= 0 && i < g.sentencePages.length; i++) {
      if (g.sentencePages[i] > p) break;
      if (g.sentencePages[i] === p) {
        s = i;
        break;
      }
    }
    if (s < 0) s = g.pageFirstSentence[p];
    for (const el of Array.from(document.querySelectorAll('#yy-content .s[data-s="' + s + '"]'))) {
      const w = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
      for (let t = w.nextNode() as Text | null; t; t = w.nextNode() as Text | null) {
        if (t.parentElement!.closest('rt, rp, .yy-noteref')) continue;
        for (let i = 0; i < t.data.length; i++) {
          if (/\s/.test(t.data[i])) continue;
          const r = document.createRange();
          r.setStart(t, i);
          r.setEnd(t, i + 1);
          if (r.getClientRects()[0]) {
            (window as any).__a = { t, i };
            return { s, text: t.data.slice(i, i + 10) };
          }
        }
      }
    }
    throw new Error('sentence ' + s + ' has no text');
  });
}

/** Whether the page shown is the one where sentence s starts (what native restores to). */
const onItsPage = (page: Page, s: number): Promise<boolean> =>
  page.evaluate((s) => (window as any).yy.currentPage() === (window as any).yy.geometry().sentencePages[s], s);

/** Whether the character remembered by markPosition is fully on screen. */
function markVisible(page: Page): Promise<boolean> {
  return page.evaluate(() => {
    const { t, i } = (window as any).__a;
    const r = document.createRange();
    r.setStart(t, i);
    r.setEnd(t, i + 1);
    const b = r.getClientRects()[0];
    if (!b) return false;
    return document.documentElement.getAttribute('data-yy-mode') === 'scrolled'
      ? b.top >= 0 && b.bottom <= innerHeight
      : b.left >= 0 && b.right <= innerWidth;
  });
}

const apply = (page: Page, s: Record<string, unknown>): Promise<void> =>
  page.evaluate((s) => (window as any).yy.applySettings(s), s);
const currentPage = (page: Page): Promise<number> => page.evaluate(() => (window as any).yy.currentPage());

test('font size steps keep the reading position on screen and come back to the same page', async ({ page }) => {
  await open(page, 'hlm/s/2.html');
  await page.evaluate(() => (window as any).yy.scrollToPage(5));
  const mark = await markPosition(page);
  for (const fontSize of [20, 24, 30, 16, 15, 18]) {
    await clearMessages(page);
    await apply(page, { fontSize });
    expect(await onItsPage(page, mark.s), `fontSize ${fontSize}: page of s${mark.s} “${mark.text}”`).toBe(true);
    expect(await markVisible(page), `fontSize ${fontSize}, “${mark.text}”`).toBe(true);
    // applySettings always posts `layout`, synchronously.
    expect((await messages(page, 'layout')).length).toBe(1);
  }
  expect(await currentPage(page)).toBe(5);
});

test('reapplying the same settings does not force another layout', async ({ page }) => {
  await open(page, 'hlm/s/2.html');
  await apply(page, { fontSize: 20, margin: 32 });
  await clearMessages(page);
  await apply(page, { fontSize: 20, margin: 32 });
  expect((await messages(page, 'layout')).length).toBe(0);
  await apply(page, { fontSize: 24 });
  expect((await messages(page, 'layout')).length).toBe(1);
});

test.describe('wide', () => {
  test.use({ viewport: { width: 1180, height: 820 } });
  test('paper, font, columns, margins and spacing keep it too', async ({ page }) => {
    await open(page, 'hlm/s/2.html');
    await page.evaluate(() => (window as any).yy.scrollToPage(3));
    const mark = await markPosition(page);
    const steps = [
      { paper: 'kami' },
      { cols: 2 },
      { font: 'kai' },
      { margin: 40 },
      { lineHeight: 2.4 },
      { paragraphSpacing: 1 },
      { justify: 0, indent: 0 },
      { paper: 'eink' },
    ];
    for (const s of steps) {
      await apply(page, s);
      expect(await onItsPage(page, mark.s), JSON.stringify(s)).toBe(true);
      expect(await markVisible(page), JSON.stringify(s)).toBe(true);
      expect((await checkPaginated(page)).problems, JSON.stringify(s)).toEqual([]);
    }
    await apply(page, { paper: 'plain', cols: 1, font: null, margin: 24, lineHeight: null, paragraphSpacing: null, justify: null, indent: null });
    expect(await currentPage(page)).toBe(3);
  });
});

test('after a swipe, the new page is what is kept', async ({ page }) => {
  await open(page, 'hlm/s/2.html', { paging: 'snap' });
  // What native paging (or a user swipe) does: the page moves without the JS API.
  await page.evaluate(() => window.scrollTo(4 * innerWidth, 0));
  await page.waitForTimeout(400); // the reader takes the new position once scrolling settles
  const mark = await markPosition(page);
  await apply(page, { fontSize: 24 });
  expect(await onItsPage(page, mark.s)).toBe(true);
  expect(await markVisible(page)).toBe(true);
  await apply(page, { fontSize: 18 });
  expect(await currentPage(page)).toBe(4);
});

test('resizing re-lays out, posts `layout` and keeps the position', async ({ page }) => {
  await open(page, 'hlm/s/2.html');
  await page.evaluate(() => (window as any).yy.scrollToPage(5));
  const mark = await markPosition(page);
  await clearMessages(page);
  await page.setViewportSize({ width: 430, height: 932 });
  const [layout] = await waitMessages(page, 'layout');
  expect(layout.pageWidth).toBe(430);
  expect(layout.pageHeight).toBe(932);
  expect(await onItsPage(page, mark.s)).toBe(true);
  expect(await markVisible(page)).toBe(true);
  expect((await checkPaginated(page)).problems).toEqual([]);
  await clearMessages(page);
  await page.setViewportSize({ width: 393, height: 852 });
  await waitMessages(page, 'layout');
  expect(await currentPage(page)).toBe(5);
});

test('switching to scrolled mode and back keeps the position', async ({ page }) => {
  await open(page, 'hlm/s/2.html');
  await page.evaluate(() => (window as any).yy.scrollToPage(5));
  const mark = await markPosition(page);
  await apply(page, { mode: 'scrolled' });
  expect(await page.evaluate(() => scrollX)).toBe(0);
  expect(await markVisible(page), 'the character the page started with is in the band').toBe(true);
  await apply(page, { mode: 'paginated' });
  expect(await currentPage(page)).toBe(5);
  expect(await onItsPage(page, mark.s), 'the page is the one s' + mark.s + ' starts on').toBe(true);
  expect((await checkPaginated(page)).problems).toEqual([]);
});

test('null resets to the defaults; missing keys keep their value', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  const state = (): Promise<Record<string, string | null>> =>
    page.evaluate(() => {
      const r = document.documentElement;
      const out: Record<string, string | null> = {};
      for (const a of ['paper', 'mode', 'paging', 'justify', 'indent', 'compress', 'motion', 'tint']) out[a] = r.getAttribute('data-yy-' + a);
      for (const v of ['fs', 'lh', 'ps', 'font', 'font-en', 'margin', 'top', 'bottom', 'cols']) out[v] = r.style.getPropertyValue('--yy-' + v).trim() || null;
      return out;
    });
  await apply(page, {
    paper: 'kami', mode: 'scrolled', paging: 'native', justify: 0, indent: 1, compress: false, motion: 'reduced', tint: 'ink',
    fontSize: 22, lineHeight: 1.8, paragraphSpacing: 0.5, font: 'kai', margin: 30, top: 60, bottom: 90, cols: 2,
  });
  expect(await state()).toEqual({
    paper: 'kami', mode: 'scrolled', paging: 'native', justify: '0', indent: '1', compress: '0', motion: 'reduced', tint: 'ink',
    fs: '22px', lh: '1.8', ps: '0.5em', font: 'var(--yy-kaiti)', 'font-en': 'var(--yy-latin-serif)', margin: '30px', top: '60px', bottom: '90px', cols: '2',
  });
  await apply(page, { fontSize: 20 });
  expect(await state()).toMatchObject({ paper: 'kami', fs: '20px', font: 'var(--yy-kaiti)' });
  await apply(page, {
    paper: null, mode: null, paging: null, justify: null, indent: null, compress: null, motion: null, tint: null,
    fontSize: null, lineHeight: null, paragraphSpacing: null, font: null, margin: null, top: null, bottom: null, cols: null,
  });
  expect(await state()).toEqual({
    paper: 'plain', mode: 'paginated', paging: 'native', justify: 'auto', indent: 'auto', compress: '1', motion: 'full', tint: null,
    fs: '18px', lh: null, ps: null, font: null, 'font-en': null, margin: '24px', top: '56px', bottom: '88px', cols: '1',
  });
});

test('custom tintStyle overrides reader tint vars across light/dark papers, preserves e-ink, and clears cleanly', async ({ page }) => {
  await open(page, 'beiying/s/0.html', { paper: 'kami' });
  await clearMessages(page);
  await apply(page, {
    tint: 'custom',
    tintStyle: '--yy-tc-accent-l:#2563EB;--yy-tc-accent-d:#7BB6FA;--yy-tc-accent-soft-l:#E8EFFB;--yy-tc-accent-soft-d:#222A38;--yy-tc-main-l:#2563EB;--yy-tc-main-d:#4A7AC2;--yy-tc-mk-line-l:rgba(37,99,235,0.88);--yy-tc-mk-dot-l:rgba(37,99,235,0.82);--yy-tc-mk-line-d:rgba(123,182,250,0.90);--yy-tc-mk-dot-d:rgba(123,182,250,0.84);--yy-evil:url(x)',
  });
  // Visual-only update: zero relayouts.
  expect((await messages(page, 'layout')).length).toBe(0);
  expect(await page.evaluate(() => {
    const cs = getComputedStyle(document.documentElement);
    return {
      attr: document.documentElement.getAttribute('data-yy-tint'),
      main: cs.getPropertyValue('--yy-p-main').trim(),
      mkLine: cs.getPropertyValue('--yy-mk-line').trim(),
      evil: document.documentElement.style.getPropertyValue('--yy-evil').trim(),
    };
  })).toEqual({
    attr: 'custom',
    main: '#2563EB',
    mkLine: 'rgba(37,99,235,0.88)',
    evil: '',
  });

  // Dark paper switches automatically to dark custom mark/main vars.
  await apply(page, { paper: 'kaminight' });
  expect(await page.evaluate(() => {
    const cs = getComputedStyle(document.documentElement);
    return {
      main: cs.getPropertyValue('--yy-p-main').trim(),
      mkLine: cs.getPropertyValue('--yy-mk-line').trim(),
    };
  })).toEqual({
    main: '#4A7AC2',
    mkLine: 'rgba(123,182,250,0.90)',
  });

  // E-ink paper stays monochrome regardless of custom tint.
  await apply(page, { paper: 'eink' });
  expect(await page.evaluate(() => {
    const cs = getComputedStyle(document.documentElement);
    return {
      main: cs.getPropertyValue('--yy-p-main').trim(),
      mkLine: cs.getPropertyValue('--yy-mk-line').trim(),
    };
  })).toEqual({
    main: '#141414',
    mkLine: '#1F1F1F',
  });

  // Switching back to preset clears inline --yy-tc-* properties.
  await apply(page, { paper: 'kami', tint: 'sage', tintStyle: null });
  expect(await page.evaluate(() => ({
    attr: document.documentElement.getAttribute('data-yy-tint'),
    varVal: document.documentElement.style.getPropertyValue('--yy-tc-main-l').trim(),
  }))).toEqual({
    attr: 'sage',
    varVal: '',
  });
});

test('我的纸: its colours and texture over the preset, and gone again with null', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  const look = (): Promise<{ bg: string; ink: string; scheme: string; texture: string; ps: string }> =>
    page.evaluate(() => {
      const r = getComputedStyle(document.documentElement);
      const s = getComputedStyle(document.querySelector('#yy-content p .s') as Element);
      return { bg: r.backgroundColor, ink: s.color, scheme: r.colorScheme, texture: r.backgroundImage, ps: r.getPropertyValue('--yy-p-ps').trim() };
    });
  await apply(page, { paper: 'kaminight', paperStyle: '--yy-p-bg:#18202B;--yy-p-ink:#C9D3DE;color-scheme:dark;--yy-x:red', texture: 'linen' });
  const mine = await look();
  expect(mine).toMatchObject({ bg: 'rgb(24, 32, 43)', ink: 'rgb(201, 211, 222)', scheme: 'dark', ps: '.3em' });
  expect(mine.texture).toContain('repeating-linear-gradient');
  expect(await page.evaluate(() => document.documentElement.style.getPropertyValue('--yy-x'))).toBe('');
  await apply(page, { paper: 'plain', paperStyle: null, texture: null });
  expect(await look()).toMatchObject({ bg: 'rgb(255, 255, 255)', texture: 'none' });

  // Custom background image changes are visual-only (zero relayout) and reject unsafe URLs.
  await clearMessages(page);
  await apply(page, { bgImage: '/papers/a1b2c3d4e5f67890.jpg', bgImageMode: 'stretch', bgImageOpacity: 0.8 });
  expect((await messages(page, 'layout')).length).toBe(0);
  expect(await page.evaluate(() => ({
    img: document.documentElement.getAttribute('data-yy-bg-img'),
    mode: document.documentElement.getAttribute('data-yy-bg-mode'),
    varImg: document.documentElement.style.getPropertyValue('--yy-p-bg-img').trim(),
    alpha: document.documentElement.style.getPropertyValue('--yy-p-bg-alpha').trim(),
  }))).toEqual({
    img: '1',
    mode: 'stretch',
    varImg: 'url(/papers/a1b2c3d4e5f67890.jpg)',
    alpha: '0.8',
  });
  await apply(page, { bgImage: '/papers/../escape.png' });
  expect(await page.evaluate(() => document.documentElement.getAttribute('data-yy-bg-img'))).toBeNull();
  await apply(page, { bgImage: null, bgImageMode: null, bgImageOpacity: null });
  expect((await messages(page, 'layout')).length).toBe(0);
});

test('font keywords choose the CJK face and a matching Latin face', async ({ page }) => {
  // Core writes only --yy-font; the reader derives the Latin face.
  await open(page, 'gatsby/s/4.html', { font: 'serif' });
  const vars = (): Promise<string[]> =>
    page.evaluate(() => ['--yy-font', '--yy-font-en'].map((v) => document.documentElement.style.getPropertyValue(v).trim()));
  expect(await vars()).toEqual(['var(--yy-serif)', 'var(--yy-latin-serif)']);
  await apply(page, { font: 'sans' });
  expect(await vars()).toEqual(['var(--yy-sans)', 'var(--yy-sans)']);
  await apply(page, { font: 'Georgia, serif' });
  expect(await vars()).toEqual(['Georgia, serif', 'Georgia, serif']);
  const family = await page.evaluate(() => getComputedStyle(document.querySelector('#yy-content p .s') as Element).fontFamily);
  expect(family).toContain('Georgia');
  expect(await page.evaluate(() => (window as any).yy.settings().font)).toBe('Georgia, serif');
});

test('墨水屏模式 overrides presets and 我的纸 to pure white/black, decoupled from 铅纸', async ({ page }) => {
  await open(page, 'image/s/0.html');
  const look = (): Promise<{ bg: string; ink: string; texture: string; imgFilter: string }> =>
    page.evaluate(() => {
      const r = getComputedStyle(document.documentElement);
      const s = getComputedStyle(document.querySelector('#yy-content p .s') as Element);
      const img = document.querySelector('#yy-content img') as Element | null;
      return {
        bg: r.backgroundColor,
        ink: s.color,
        texture: r.backgroundImage,
        imgFilter: img ? getComputedStyle(img).filter : 'none',
      };
    });
  // 铅纸 (paper: 'eink') keeps warm-grey grain and normal colour illustrations.
  await apply(page, { paper: 'eink', eink: false, einkGray: false });
  const lead = await look();
  expect(lead.bg).toBe('rgb(233, 232, 227)');
  expect(lead.ink).toBe('rgb(20, 20, 20)');
  expect(lead.texture).toContain('svg+xml');
  expect(lead.imgFilter).toBe('none');

  // 墨水屏模式 overrides even 我的纸 inline colours and texture to pure white/black.
  await apply(page, { paper: 'kaminight', paperStyle: '--yy-p-bg:#18202B;--yy-p-ink:#C9D3DE;color-scheme:dark', texture: 'linen', eink: true, einkGray: true });
  const einkGrayOn = await look();
  expect(einkGrayOn.bg).toBe('rgb(255, 255, 255)');
  expect(einkGrayOn.ink).toBe('rgb(0, 0, 0)');
  expect(einkGrayOn.texture).toBe('none');
  expect(einkGrayOn.imgFilter).toContain('grayscale');

  // Colour e-ink: disabling grayscale keeps pure white/black page while preserving artwork colour.
  await apply(page, { eink: true, einkGray: false });
  const einkColor = await look();
  expect(einkColor.bg).toBe('rgb(255, 255, 255)');
  expect(einkColor.imgFilter).toBe('none');

  // Turning 墨水屏模式 off restores the underlying 我的纸 without touching synced paper settings.
  await apply(page, { eink: false, einkGray: false });
  const restored = await look();
  expect(restored.bg).toBe('rgb(24, 32, 43)');
  expect(restored.texture).toContain('repeating-linear-gradient');
});

test('EPUB publisher CSS on spans, wildcards, and secondary classes honors reader font settings', async ({ page }) => {
  const customHtml = `<!DOCTYPE html>
<html lang="zh-CN" data-yy-paper="plain" data-yy-mode="paginated" data-yy-paging="snap"
      data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="1" data-yy-motion="full"
      style="--yy-fs:18px;--yy-margin:24px;--yy-top:56px;--yy-bottom:88px;--yy-cols:1">
<head>
<meta charset="utf-8">
<style>
  * { font-family: "PublisherWildcard", fantasy; }
  span.calibre2 { font-family: "PublisherBody", cursive; }
  p.quote { font-family: "PublisherQuote", monospace; }
  span.inline-accent { font-family: "PublisherInline", monospace; }
</style>
<link rel="stylesheet" href="/app/reader.css">
</head>
<body>
<main id="yy-content" class="yy-section" data-section="0">
  <h2><span class="calibre2"><span class="s" data-s="0">第一章</span></span></h2>
  <div class="yy-meta">读 1 分钟 · 听 1 分钟</div>
  <p class="calibre1"><span class="calibre2"><span class="s" data-s="1">这是第一段正文内容，用来测试出版社内联字体样式覆盖。</span></span></p>
  <p class="calibre1"><span class="calibre2"><span class="s" data-s="2">这是第二段正文内容，包含更多文字以确保成为主导正文样式。</span></span></p>
  <p class="quote"><span class="s" data-s="3">这是一段引文。</span><span class="inline-accent"><span class="s" data-s="4">强调句。</span></span></p>
</main>
<script src="/app/reader.js"></script>
</body>
</html>`;

  await page.route('**/book/epub-font-test/s/0.html', (route) =>
    route.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: customHtml }),
  );
  await open(page, 'epub-font-test/s/0.html');

  const families = () =>
    page.evaluate(() => {
      const f = (sel: string) => getComputedStyle(document.querySelector(sel) as Element).fontFamily;
      return {
        title: f('#yy-content h2 .s'),
        body: f('#yy-content p.calibre1 .s'),
        quote: f('#yy-content p.quote .s[data-s="3"]'),
        accent: f('#yy-content span.inline-accent .s'),
        meta: f('#yy-content .yy-meta'),
      };
    });

  // Paper default (no explicit user font): dominant Calibre span is overridden by paper sans,
  // while deliberate publisher quote/inline variations keep their publisher font.
  const initial = await families();
  expect(initial.body).not.toContain('PublisherBody');
  expect(initial.body).not.toContain('PublisherWildcard');
  expect(initial.quote).toContain('PublisherQuote');
  expect(initial.accent).toContain('PublisherInline');

  // Explicit user font (`kai` or custom `fontFace` stack): overrides all text blocks and spans,
  // while keeping `.yy-meta` in UI sans.
  await apply(page, { font: '"yy-notoserif", var(--yy-serif)' });
  const chosen = await families();
  expect(chosen.title).toContain('yy-notoserif');
  expect(chosen.body).toContain('yy-notoserif');
  expect(chosen.quote).toContain('yy-notoserif');
  expect(chosen.accent).toContain('yy-notoserif');
  expect(chosen.meta).not.toContain('yy-notoserif');

  // Resetting font to null restores paper default and publisher deliberate quote font.
  await apply(page, { font: null });
  const reset = await families();
  expect(reset.body).not.toContain('PublisherBody');
  expect(reset.quote).toContain('PublisherQuote');
});

test('publisher font mode preserves embedded EPUB fonts across body, headings, footnotes, and annotations', async ({ page }) => {
  const customHtml = `<!DOCTYPE html>
<html lang="zh-CN" data-yy-paper="plain" data-yy-mode="paginated" data-yy-paging="snap"
      data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="1" data-yy-motion="full"
      data-yy-font="publisher"
      style="--yy-fs:18px;--yy-margin:24px;--yy-top:56px;--yy-bottom:88px;--yy-cols:1">
<head>
<meta charset="utf-8">
<style>
  body { font-family: "BookSong", serif; }
  h2.chapter-title { font-family: "BookTitle", serif; }
  p.pizhu { font-family: "BookKaiti", cursive; }
  aside.fn { font-family: "BookFangSong", serif; }
  aside.fn span.fn-author { font-family: "BookAuthorNote", cursive; }
</style>
<link rel="stylesheet" href="/app/reader.css">
</head>
<body>
<main id="yy-content" class="yy-section" data-section="0">
  <h2 class="chapter-title"><span class="s" data-s="0">第一回　甄士隐梦幻识通灵</span></h2>
  <div class="yy-meta">读 1 分钟 · 听 1 分钟</div>
  <p><span class="s" data-s="1">此开卷第一回也。作者自云因曾历过一番梦幻之后，故将真事隐去。</span><span style="font-family: 'BookInlineNote', cursive"><span class="s" data-s="2">【甲戌侧批：自占地步。】</span></span></p>
  <p><span class="s" data-s="3">虽我未学，下笔无文，又何妨用假语村言，敷演出一段故事来，亦可使闺阁昭传。</span></p>
  <p class="pizhu"><span class="s" data-s="4">脂砚斋重评石头记批注段落。</span></p>
  <aside epub:type="footnote" id="fn1" class="yy-footnote fn"><p>【注一】<span class="fn-author">甲戌本</span>此句异文甚多。</p></aside>
</main>
<script src="/app/reader.js"></script>
</body>
</html>`;

  await page.route('**/book/epub-publisher-font/s/0.html', (route) =>
    route.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: customHtml }),
  );
  await open(page, 'epub-publisher-font/s/0.html');

  const snapshot = () =>
    page.evaluate(() => {
      const f = (sel: string) => getComputedStyle(document.querySelector(sel) as Element).fontFamily;
      return {
        attr: document.documentElement.getAttribute('data-yy-font'),
        title: f('#yy-content h2.chapter-title .s'),
        body: f('#yy-content p:not(.pizhu) .s[data-s="1"]'),
        inlineNote: f('#yy-content span[style] .s[data-s="2"]'),
        pizhu: f('#yy-content p.pizhu .s'),
        footnote: f('#yy-content aside.yy-footnote p'),
        footnoteAuthor: f('#yy-content aside.yy-footnote span.fn-author'),
        meta: f('#yy-content .yy-meta'),
      };
    });

  // Initial load with data-yy-font="publisher": every distinct book font survives intact.
  const pub = await snapshot();
  expect(pub.attr).toBe('publisher');
  expect(pub.title).toContain('BookTitle');
  expect(pub.body).toContain('BookSong');
  expect(pub.inlineNote).toContain('BookInlineNote');
  expect(pub.pizhu).toContain('BookKaiti');
  expect(pub.footnote).toContain('BookFangSong');
  expect(pub.footnoteAuthor).toContain('BookAuthorNote');
  expect(pub.meta).not.toContain('BookSong');

  // Switching to an explicit reader font overrides every book zone.
  await apply(page, { font: '"yy-notoserif", var(--yy-serif)' });
  const forced = await snapshot();
  expect(forced.attr).toBe('1');
  expect(forced.title).toContain('yy-notoserif');
  expect(forced.body).toContain('yy-notoserif');
  expect(forced.inlineNote).toContain('yy-notoserif');
  expect(forced.pizhu).toContain('yy-notoserif');
  expect(forced.footnote).toContain('yy-notoserif');
  expect(forced.footnoteAuthor).toContain('yy-notoserif');

  // Switching back to publisher restores all distinct embedded fonts live without reload.
  await apply(page, { font: 'publisher' });
  const restored = await snapshot();
  expect(restored.attr).toBe('publisher');
  expect(restored.title).toContain('BookTitle');
  expect(restored.body).toContain('BookSong');
  expect(restored.inlineNote).toContain('BookInlineNote');
  expect(restored.pizhu).toContain('BookKaiti');
  expect(restored.footnote).toContain('BookFangSong');
  expect(restored.footnoteAuthor).toContain('BookAuthorNote');

  // Plain book with no stylesheet font falls back to paper font in publisher mode.
  await open(page, 'beiying/s/0.html');
  const paperDefaultFont = await page.evaluate(() => getComputedStyle(document.querySelector('#yy-content p .s') as Element).fontFamily);
  await apply(page, { font: 'publisher' });
  const fallbackFont = await page.evaluate(() => getComputedStyle(document.querySelector('#yy-content p .s') as Element).fontFamily);
  expect(fallbackFont).toBe(paperDefaultFont);
});

test('literal leading spaces keep one indent across paper, font and indent settings', async ({ page }) => {
  const customHtml = `<!DOCTYPE html>
<html lang="zh-CN" data-yy-paper="plain" data-yy-mode="scrolled" data-yy-paging="snap"
      data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="1" data-yy-motion="full"
      style="--yy-fs:18px;--yy-margin:24px;--yy-top:56px;--yy-bottom:88px;--yy-cols:1">
<head>
<meta charset="utf-8">
<style>
  p.double { text-indent: 2em; }
  p.center { text-align: center; }
</style>
<link rel="stylesheet" href="/app/reader.css">
</head>
<body>
<main id="yy-content" class="yy-section" data-section="0">
  <h2><span class="s" data-s="0">第一章</span></h2>
  <p id="p-ideograph">　　<span class="s" data-s="1">这是用全角空格缩进的第一段正文，用来验证不会与首行缩进叠加。</span></p>
  <p id="p-nbsp">&nbsp;&nbsp;&nbsp;&nbsp;<span class="s" data-s="2">这是用四个不换行空格缩进的第二段正文，同样不能缩进过多。</span></p>
  <p id="p-double" class="double">　　<span class="s" data-s="3">这是出版社同时写了样式缩进和全角空格的第三段正文。</span></p>
  <p id="p-span"><span class="w">　　</span><span class="s" data-s="4">这是包在行内标签里的全角空格缩进的第四段正文。</span></p>
  <p id="p-center" class="center">　　<span class="s" data-s="5">居中题记</span></p>
  <p id="p-flush"><span class="s" data-s="6">这行原本贴左。</span></p>
</main>
<script src="/app/reader.js"></script>
</body>
</html>`;

  await page.route('**/book/indent-test/s/0.html', (route) =>
    route.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: customHtml }),
  );
  await open(page, 'indent-test/s/0.html');

  const measureIndents = () =>
    page.evaluate(() => {
      const offsetOf = (id: string) => {
        const p = document.getElementById(id)!;
        const s = p.querySelector('.s')!;
        const r = document.createRange();
        r.setStart(s.firstChild!, 0);
        r.setEnd(s.firstChild!, 1);
        return Math.round(r.getClientRects()[0].left - p.getBoundingClientRect().left);
      };
      const fs = parseFloat(getComputedStyle(document.getElementById('p-ideograph')!).fontSize);
      return {
        fs,
        ideograph: offsetOf('p-ideograph'),
        nbsp: offsetOf('p-nbsp'),
        dbl: offsetOf('p-double'),
        span: offsetOf('p-span'),
        flush: offsetOf('p-flush'),
        centerHasLi: !!document.querySelector('#p-center .yy-li'),
      };
    });

  for (const settings of [
    { paper: 'plain', font: null, indent: null },
    { paper: 'plain', font: 'sans', indent: null },
    { paper: 'plain', font: 'serif', indent: null },
    { paper: 'kami', font: 'sans', indent: null },
    { paper: 'plain', font: 'sans', indent: true },
    { paper: 'plain', font: 'sans', indent: false },
    { paper: 'plain', font: 'sans', indent: null },
  ]) {
    await apply(page, settings);
    const measured = await measureIndents();
    const expected = settings.indent === false ? 0 : Math.round(measured.fs * 2);
    for (const offset of [measured.ideograph, measured.nbsp, measured.dbl, measured.span]) {
      expect(Math.abs(offset - expected), JSON.stringify(settings)).toBeLessThanOrEqual(2);
    }
    expect(measured.flush).toBeLessThanOrEqual(2);
    expect(measured.centerHasLi).toBe(false);
  }
});

test('fontWeight overrides normal publisher body weight while preserving bold emphasis and resetting cleanly', async ({ page }) => {
  const customHtml = `<!DOCTYPE html>
<html lang="zh-CN" data-yy-paper="plain" data-yy-mode="paginated" data-yy-paging="snap"
      data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="1" data-yy-motion="full"
      style="--yy-fs:18px;--yy-margin:24px;--yy-top:56px;--yy-bottom:88px;--yy-cols:1">
<head>
<meta charset="utf-8">
<style>
  p.body { font-weight: 400; }
  span.calibre2 { font-weight: normal; }
  span.emph { font-weight: 700; }
</style>
<link rel="stylesheet" href="/app/reader.css">
</head>
<body>
<main id="yy-content" class="yy-section" data-section="0">
  <h2><span class="s" data-s="0">第一章</span></h2>
  <p class="body"><span class="calibre2"><span class="s" data-s="1">这是常规正文段落，包含足够多的文字来确定正文默认字重。</span></span></p>
  <p class="body"><span class="s" data-s="2">这一段里有</span><strong id="st"><span class="s" data-s="3">加粗强调</span></strong><span class="s" data-s="4">和</span><span class="emph" id="em"><span class="s" data-s="5">样式粗体</span></span><span class="s" data-s="6">。</span></p>
</main>
<script src="/app/reader.js"></script>
</body>
</html>`;

  await page.route('**/book/weight-test/s/0.html', (route) =>
    route.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: customHtml }),
  );
  await open(page, 'weight-test/s/0.html');

  const weights = () =>
    page.evaluate(() => ({
      body: getComputedStyle(document.querySelector('p.body .s[data-s="1"]')!).fontWeight,
      plain: getComputedStyle(document.querySelector('p.body .s[data-s="2"]')!).fontWeight,
      strong: getComputedStyle(document.querySelector('#st .s')!).fontWeight,
      emph: getComputedStyle(document.querySelector('#em .s')!).fontWeight,
      attr: document.documentElement.getAttribute('data-yy-fw'),
    }));

  expect((await weights()).attr).toBeNull();
  expect((await weights()).body).toBe('400');

  await apply(page, { fontWeight: 500 });
  const w500 = await weights();
  expect(w500.attr).toBe('1');
  expect(w500.body).toBe('500');
  expect(w500.plain).toBe('500');
  expect(Number(w500.strong)).toBeGreaterThanOrEqual(700);
  expect(Number(w500.emph)).toBe(700);

  await apply(page, { fontWeight: 300 });
  const w300 = await weights();
  expect(w300.body).toBe('300');
  expect(w300.plain).toBe('300');

  await apply(page, { fontWeight: null });
  const reset = await weights();
  expect(reset.attr).toBeNull();
  expect(reset.body).toBe('400');
});

test('single-weight fonts get optical weight synthesis while multi-weight fonts stay native and bare span rules cannot block weight', async ({ page }) => {
  const customHtml = `<!DOCTYPE html>
<html lang="zh-CN" data-yy-paper="kami" data-yy-mode="scrolled" data-yy-paging="snap"
      data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="1" data-yy-motion="full"
      style="--yy-fs:18px;--yy-margin:24px;--yy-top:24px;--yy-bottom:24px;--yy-cols:1">
<head>
<meta charset="utf-8">
<style>
  span { font-weight: 400; }
</style>
<link rel="stylesheet" href="/app/reader.css">
</head>
<body>
<main id="yy-content" class="yy-section" data-section="0">
  <p class="body"><span class="s" data-s="0">我冒了严寒，回到相隔二千余里，别了二十余年的故乡去。</span><strong id="st"><span class="s" data-s="1">重点强调</span></strong><span class="s" data-s="2">。</span></p>
</main>
<script src="/app/reader.js"></script>
</body>
</html>`;

  await page.route('**/book/weight-opt/s/0.html', (route) =>
    route.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: customHtml }),
  );
  await open(page, 'weight-opt/s/0.html');

  // Bare `span { font-weight: 400 }` must not block `.yy-w` weight inheritance onto `.s`.
  await apply(page, { fontWeight: 500 });
  const sWeight500 = await page.evaluate(() => getComputedStyle(document.querySelector('p.body .s[data-s="0"]')!).fontWeight);
  expect(sWeight500).toBe('500');

  // Probe whether a given family is natively single-weight on this OS/browser.
  const isSingleWeight = (fam: string) =>
    page.evaluate((f) => {
      const c = document.createElement('canvas');
      c.width = 200;
      c.height = 50;
      const ctx = c.getContext('2d')!;
      const ink = (w: number) => {
        ctx.clearRect(0, 0, c.width, c.height);
        ctx.fillStyle = '#000';
        ctx.font = `${w} 24px ${f}`;
        ctx.fillText('永国龙繁严寒', 4, 36);
        const d = ctx.getImageData(0, 0, c.width, c.height).data;
        let s = 0;
        for (let i = 3; i < d.length; i += 4) s += d[i];
        return s;
      };
      const i4 = ink(400) || 1;
      return ink(300) / i4 > 0.94 && ink(500) / i4 < 1.06;
    }, fam);

  // On any single-weight CJK family (SimSun / STSong / KaiTi on Windows), all 5 stops must produce
  // distinct rendered outputs and optical tokens must clear cleanly on reset.
  for (const fam of ['"SimSun"', '"STSong"']) {
    if (!(await isSingleWeight(fam))) continue;
    await apply(page, { font: fam, fontWeight: null });
    const hashes = new Set<string>();
    for (const fw of [300, null, 500, 600, 700]) {
      await apply(page, { font: fam, fontWeight: fw });
      const st = await page.evaluate(() => {
        const r = document.documentElement;
        return {
          syn: r.getAttribute('data-yy-fw-syn'),
          stroke: r.style.getPropertyValue('--yy-fw-stroke').trim(),
          eff: r.style.getPropertyValue('--yy-fw-eff').trim(),
        };
      });
      if (fw === 300) expect(st.syn).toBe('light');
      else if (fw === null) {
        expect(st.syn).toBeNull();
        expect(st.stroke).toBe('');
        expect(st.eff).toBe('');
      } else if (fw === 500 || fw === 600) {
        expect(st.syn === 'stroke' || st.syn === 'stroke-bold').toBe(true);
        expect(st.stroke).not.toBe('');
      }
      const png = await page.locator('#yy-content p.body').screenshot();
      hashes.add(png.toString('base64'));
    }
    expect(hashes.size, `${fam} should render 5 distinct visual weights`).toBe(5);
  }

  // On a true multi-weight / variable serif font (when installed), optical synthesis stays off.
  if (!(await isSingleWeight('"Noto Serif SC"'))) {
    for (const fw of [300, 500, 600, 700]) {
      await apply(page, { font: '"Noto Serif SC"', fontWeight: fw });
      const syn = await page.evaluate(() => document.documentElement.getAttribute('data-yy-fw-syn'));
      expect(syn, `native variable Noto Serif SC should not synthesize at ${fw}`).toBeNull();
    }
  }

  await apply(page, { fontWeight: null });
  const cleared = await page.evaluate(() => ({
    fw: document.documentElement.getAttribute('data-yy-fw'),
    syn: document.documentElement.getAttribute('data-yy-fw-syn'),
    stroke: document.documentElement.style.getPropertyValue('--yy-fw-stroke'),
    eff: document.documentElement.style.getPropertyValue('--yy-fw-eff'),
  }));
  expect(cleared).toEqual({ fw: null, syn: null, stroke: '', eff: '' });
});

test('publisher outer horizontal margins do not stack on --yy-margin while boxed callouts keep padding', async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 780 });
  const customHtml = `<!DOCTYPE html>
<html lang="zh-CN" data-yy-paper="plain" data-yy-mode="paginated" data-yy-paging="snap"
      data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="1" data-yy-motion="full"
      style="--yy-fs:22px;--yy-margin:24px;--yy-top:56px;--yy-bottom:88px;--yy-cols:1">
<head>
<meta charset="utf-8">
<style>
  div.intro { margin: 0 1em; padding: 0 0.5em; }
  p.body { margin: 0 1em 0.6em 1em; text-indent: 2em; }
  div.callout { border-left: 3px solid #999; padding: 0 12px; }
</style>
<link rel="stylesheet" href="/app/reader.css">
</head>
<body>
<main id="yy-content" class="yy-section" data-section="0">
  <div class="intro">
    <p class="body" id="p1"><span class="s" data-s="0">可惜灿烂的东西总是短暂的，短暂的“寒武纪”之后，地球生命又进入了长达五六亿年的龟速进化时代。</span></p>
    <p class="body" id="p2"><span class="s" data-s="1">而人类，也在乌龟的赛跑中快了别人半拍，成为了地球生命的佼佼者。</span></p>
    <div class="callout" id="box"><p><span class="s" data-s="2">带边框提示框保留自身内边距。</span></p></div>
  </div>
</main>
<script src="/app/reader.js"></script>
</body>
</html>`;

  await page.route('**/book/pub-margins/s/0.html', (route) =>
    route.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: customHtml }),
  );
  await open(page, 'pub-margins/s/0.html');

  const measure = () =>
    page.evaluate(() => {
      const p = document.getElementById('p1')!.getBoundingClientRect();
      const box = document.getElementById('box')!;
      return {
        pLeft: Math.round(p.left),
        pRight: Math.round(360 - p.right),
        boxPadLeft: parseFloat(getComputedStyle(box).paddingLeft),
      };
    });

  const m24 = await measure();
  expect(m24.pLeft).toBe(24);
  expect(m24.pRight).toBe(24);
  expect(m24.boxPadLeft).toBe(12);

  await apply(page, { margin: 14 });
  const m14 = await measure();
  expect(m14.pLeft).toBe(14);
  expect(m14.pRight).toBe(14);

  await apply(page, { margin: 32 });
  const m32 = await measure();
  expect(m32.pLeft).toBe(32);
  expect(m32.pRight).toBe(32);
});

test('inline rare-character glyph images match line height and blend cleanly without shrinking real illustrations', async ({ page }) => {
  await page.setViewportSize({ width: 420, height: 820 });
  // Crisp monochrome black-on-white rare character glyph (120×120) and a red colored seal (100×100).
  const monoGlyphSvg = `<svg xmlns="http://www.w3.org/2000/svg" width="120" height="120" viewBox="0 0 120 120">
    <rect width="120" height="120" fill="#ffffff"/>
    <path d="M18 22 H102 V32 H30 V92 H102 V102 H18 Z M46 44 H94 V54 H46 Z M44 64 H96 V74 H44 Z M66 36 V86 H76 V36 Z" fill="#111111"/>
  </svg>`;
  const redSealSvg = `<svg xmlns="http://www.w3.org/2000/svg" width="100" height="100" viewBox="0 0 100 100">
    <rect width="100" height="100" fill="#ffffff"/>
    <rect x="12" y="12" width="76" height="76" rx="8" fill="#c82828"/>
    <circle cx="50" cy="50" r="18" fill="#ffffff"/>
  </svg>`;
  const largePicSvg = `<svg xmlns="http://www.w3.org/2000/svg" width="400" height="400" viewBox="0 0 400 400">
    <rect width="400" height="400" fill="#3a6ea5"/>
  </svg>`;
  const wideFormulaSvg = `<svg xmlns="http://www.w3.org/2000/svg" width="240" height="60" viewBox="0 0 240 60">
    <rect width="240" height="60" fill="#ffffff"/>
    <rect x="12" y="24" width="216" height="12" fill="#111111"/>
  </svg>`;

  const customHtml = `<!DOCTYPE html>
<html lang="zh-CN" data-yy-paper="kami" data-yy-mode="scrolled" data-yy-paging="snap"
      data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="1" data-yy-motion="full"
      style="--yy-fs:18px;--yy-margin:24px;--yy-top:56px;--yy-bottom:88px;--yy-cols:1">
<head>
<meta charset="utf-8">
<style>
  .zi-css { height: 1em; }
  .zi-mid { height: 1.2em; vertical-align: middle; }
  .raised { height: 2.5em; }
</style>
<link rel="stylesheet" href="/app/reader.css">
</head>
<body>
<main id="yy-content" class="yy-section" data-section="0">
  <p id="p-ref"><span class="s" data-s="0">前面留饭，不可久待，遂从夹道中自便出门去了。</span></p>
  <p id="p-raw"><span class="s" data-s="1">玉在</span><img id="raw-zi" src="../r/mono.svg" alt="匵"><span class="s" data-s="1">中求善价，钗于奁内待时飞。</span></p>
  <p id="p-css"><span class="s" data-s="2">圣上亲赐</span><img id="css-zi" class="zi-css" src="../r/mono.svg"><span class="s" data-s="2">苓香念珠，岂可越仙</span><img id="mid-zi" class="zi-mid" src="../r/mono.svg"><span class="s" data-s="2">而进也？</span></p>
  <p id="p-inline"><span class="s" data-s="3">内联</span><img id="inline-zi" src="../r/mono.svg" style="height: 1em; vertical-align: -0.1em"><span class="s" data-s="3">字图与属性</span><img id="attr-zi" src="../r/mono.svg" width="100" height="100"><span class="s" data-s="3">字图和晚载</span><img id="late-zi" src="../r/late.svg"><span class="s" data-s="3">字图。</span></p>
  <p id="p-red"><span class="s" data-s="4">盖上</span><img id="red-seal" src="../r/red.svg"><span class="s" data-s="4">朱文印章。</span></p>
  <p id="p-guards"><img id="en-drop" src="../r/mono.svg"><span class="s" data-s="5">he quick brown fox.</span></p>
  <p id="p-raised"><img id="raised-init" class="raised" src="../r/mono.svg"><span class="s" data-s="6">首字抬高样式。</span></p>
  <p id="p-colon"><span class="s" data-s="7">扫码关注：</span><img id="colon-qr" src="../r/mono.svg"></p>
  <p id="p-br"><span class="s" data-s="8">前文。</span><br><img id="br-pic" src="../r/mono.svg"><br><span class="s" data-s="9">后文。</span></p>
  <p id="p-standalone"><img id="standalone" src="../r/mono.svg"></p>
  <p id="p-large"><span class="s" data-s="10">大图</span><img id="large-pic" src="../r/large.svg"><span class="s" data-s="10">不应缩成字。</span></p>
  <p id="p-wide"><span class="s" data-s="11">公式</span><img id="wide-pic" src="../r/wide.svg"><span class="s" data-s="11">不应误判为单字。</span></p>
</main>
<script src="/app/reader.js"></script>
</body>
</html>`;

  await page.route('**/book/glyph-test/s/0.html', (route) =>
    route.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: customHtml }),
  );
  await page.route('**/book/glyph-test/r/mono.svg', (route) =>
    route.fulfill({ status: 200, contentType: 'image/svg+xml', body: monoGlyphSvg }),
  );
  await page.route('**/book/glyph-test/r/late.svg', async (route) => {
    await new Promise((r) => setTimeout(r, 80));
    await route.fulfill({ status: 200, contentType: 'image/svg+xml', body: monoGlyphSvg });
  });
  await page.route('**/book/glyph-test/r/red.svg', (route) =>
    route.fulfill({ status: 200, contentType: 'image/svg+xml', body: redSealSvg }),
  );
  await page.route('**/book/glyph-test/r/large.svg', (route) =>
    route.fulfill({ status: 200, contentType: 'image/svg+xml', body: largePicSvg }),
  );
  await page.route('**/book/glyph-test/r/wide.svg', (route) =>
    route.fulfill({ status: 200, contentType: 'image/svg+xml', body: wideFormulaSvg }),
  );

  await open(page, 'glyph-test/s/0.html');
  // Wait for the delayed inline glyph image to load and relayout.
  await page.waitForFunction(() => {
    const el = document.getElementById('late-zi') as HTMLImageElement | null;
    return !!el && el.complete && el.classList.contains('yy-glyph-fit');
  });

  const snap = () =>
    page.evaluate(() => {
      const info = (id: string) => {
        const el = document.getElementById(id)!;
        const r = el.getBoundingClientRect();
        const cs = getComputedStyle(el);
        return {
          w: Math.round(r.width * 10) / 10,
          h: Math.round(r.height * 10) / 10,
          va: cs.verticalAlign,
          blend: cs.mixBlendMode,
          filter: cs.filter,
          fit: el.classList.contains('yy-glyph-fit'),
          blended: el.classList.contains('yy-glyph-blend'),
        };
      };
      const fs = parseFloat(getComputedStyle(document.getElementById('p-raw')!).fontSize);
      return {
        fs,
        raw: info('raw-zi'),
        css: info('css-zi'),
        mid: info('mid-zi'),
        inline: info('inline-zi'),
        attr: info('attr-zi'),
        late: info('late-zi'),
        red: info('red-seal'),
        enDrop: info('en-drop'),
        raised: info('raised-init'),
        colonQr: info('colon-qr'),
        brPic: info('br-pic'),
        standalone: info('standalone'),
        largePic: info('large-pic'),
        widePic: info('wide-pic'),
      };
    });

  const s18 = await snap();
  // Unsized, attribute-sized, and late-loaded rare-character images match ~1.05em text height.
  for (const item of [s18.raw, s18.attr, s18.late]) {
    expect(item.fit).toBe(true);
    expect(item.h).toBeGreaterThanOrEqual(s18.fs * 0.95);
    expect(item.h).toBeLessThanOrEqual(s18.fs * 1.15);
    expect(item.blended).toBe(true);
    expect(item.blend).toBe('multiply');
  }
  // Publisher CSS & inline style sizes are respected (not clobbered back to raw 120px).
  expect(s18.css.fit).toBe(false);
  expect(Math.abs(s18.css.h - s18.fs)).toBeLessThanOrEqual(1.5);
  expect(s18.css.va).not.toBe('bottom');
  expect(s18.css.blended).toBe(true);
  expect(s18.mid.fit).toBe(false);
  expect(Math.abs(s18.mid.h - s18.fs * 1.2)).toBeLessThanOrEqual(1.5);
  expect(s18.mid.va).toBe('middle');
  expect(s18.inline.fit).toBe(false);
  expect(Math.abs(s18.inline.h - s18.fs)).toBeLessThanOrEqual(1.5);

  // Colored red seal is still sized to line height, but NOT monochrome-blended/inverted.
  expect(s18.red.fit).toBe(true);
  expect(s18.red.blended).toBe(false);
  expect(s18.red.blend).toBe('normal');

  // Non-glyph illustrations, drop-caps, raised initials, colon QR, <br>-isolated & wide formulas stay intact.
  expect(s18.enDrop.h).toBeGreaterThanOrEqual(100);
  expect(Math.abs(s18.raised.h - s18.fs * 2.5)).toBeLessThanOrEqual(2);
  expect(s18.colonQr.h).toBeGreaterThanOrEqual(100);
  expect(s18.brPic.h).toBeGreaterThanOrEqual(100);
  expect(s18.standalone.h).toBeGreaterThanOrEqual(100);
  expect(s18.largePic.h).toBeGreaterThanOrEqual(200);
  expect(s18.widePic.h).toBeGreaterThanOrEqual(55);

  // Scaling font size up scales all inline glyphs cleanly, and dark mode inverts monochrome glyphs only.
  await apply(page, { fontSize: 28, paper: 'dark' });
  const s28 = await snap();
  expect(s28.raw.h).toBeGreaterThanOrEqual(s28.fs * 0.95);
  expect(s28.raw.h).toBeLessThanOrEqual(s28.fs * 1.15);
  expect(Math.abs(s28.css.h - s28.fs)).toBeLessThanOrEqual(1.5);
  expect(s28.raw.blend).toBe('screen');
  expect(s28.raw.filter).toContain('invert');
  expect(s28.red.filter).toBe('none');
  expect(s28.red.blend).toBe('normal');
});

test('independent edges preserve pitch, guide only the active side and reset without a reload', async ({ page }) => {
  await open(page, 'hlm/s/2.html');
  await apply(page, { margin: 32, marginShift: 16, top: 40, bottom: 54, spacingGuide: 'left' });
  const edges = () => page.evaluate(() => {
    const css = getComputedStyle(document.body);
    return [css.paddingLeft, css.paddingRight, css.paddingTop, css.paddingBottom];
  });
  expect(await edges()).toEqual(['48px', '16px', '40px', '54px']);
  await expect(page.locator('#yy-spacing-guide > div')).toHaveCount(1);
  await expect(page.locator('#yy-spacing-guide > div')).toHaveCSS('width', '48px');
  expect((await checkPaginated(page)).problems).toEqual([]);
  await apply(page, { marginShift: -12, spacingGuide: null, cols: 2 });
  expect(await edges()).toEqual(['20px', '44px', '40px', '54px']);
  await expect(page.locator('#yy-spacing-guide')).toHaveCount(0);
  expect((await checkPaginated(page)).problems).toEqual([]);
  await apply(page, { mode: 'scrolled', marginShift: null });
  expect((await edges()).slice(0, 2)).toEqual(['32px', '32px']);
});

test('fine adjustments and compare keep the reading anchor and clear temporary guides', async ({ page }) => {
  await open(page, 'hlm/s/2.html');
  await page.evaluate(() => (window as any).yy.scrollToPage(5));
  const mark = await markPosition(page);
  for (const next of [
    { margin: 45, marginShift: 27, spacingGuide: 'left' },
    { margin: 54, marginShift: 18, spacingGuide: 'right' },
    { top: 31, bottom: 46, spacingGuide: 'both' },
    { lineHeight: 1.85, spacingGuide: 'line' },
    { paragraphSpacing: 0.65, spacingGuide: 'gap' },
  ]) {
    await apply(page, next);
    expect(await onItsPage(page, mark.s)).toBe(true);
    expect(await markVisible(page)).toBe(true);
    await expect(page.locator('#yy-spacing-guide > div').first()).toBeVisible();
  }
  await apply(page, { margin: 24, marginShift: 0, top: 56, bottom: 88, lineHeight: null, paragraphSpacing: null, spacingGuide: '' });
  await expect(page.locator('#yy-spacing-guide')).toHaveCount(0);
  expect(await currentPage(page)).toBe(5);
});

test('glossSize and glossColors customize difficult-word glosses across light, dark, and e-ink without relayout', async ({ page }) => {
  await open(page, 'pride/s/4.html', { paper: 'sage' });
  await page.evaluate(() => {
    (window as any).yy.setGlosses([
      { form: 'acknowledged', gloss: '公认' },
      { form: 'possession', gloss: '拥有' },
    ]);
  });
  await expect(page.locator('yy-gl').first()).toBeVisible();
  const readGloss = () => page.evaluate(() => {
    const el = document.querySelector('yy-gl') as HTMLElement | null;
    if (!el) return null;
    const cs = getComputedStyle(el);
    return {
      attr: document.documentElement.getAttribute('data-yy-gl-size'),
      fontSize: parseFloat(cs.fontSize),
      color: cs.color,
      top: parseFloat(el.style.top),
      evil: document.documentElement.style.getPropertyValue('--yy-evil').trim(),
    };
  });

  const base = await readGloss();
  expect(base).not.toBeNull();
  expect(base!.attr).toBeNull();

  await clearMessages(page);
  await apply(page, {
    glossSize: 'xxl',
    glossColors: '--yy-gl-l:#1F5CC4;--yy-gl-d:#7BB6FA;--yy-evil:url(x)',
  });
  expect((await messages(page, 'layout')).length).toBe(0);
  const large = await readGloss();
  expect(large!.attr).toBe('xxl');
  expect(large!.fontSize).toBeGreaterThan(base!.fontSize + 2);
  expect(large!.top).toBeLessThan(base!.top);
  expect(large!.color).toBe('rgb(31, 92, 196)');
  expect(large!.evil).toBe('');

  await clearMessages(page);
  await apply(page, { glossSize: '160%' });
  expect((await messages(page, 'layout')).length).toBe(0);
  const customPct = await readGloss();
  expect(customPct!.attr).toBeNull();
  expect(customPct!.fontSize).toBeGreaterThan(large!.fontSize);
  expect(customPct!.top).toBeLessThan(large!.top);

  await apply(page, { paper: 'kaminight' });
  const dark = await readGloss();
  expect(dark!.color).toBe('rgb(123, 182, 250)');

  await apply(page, { paper: 'eink' });
  const einkPaper = await readGloss();
  expect(einkPaper!.color).toBe('rgb(51, 51, 51)');

  await apply(page, { paper: 'sage', eink: true });
  const einkMode = await readGloss();
  expect(einkMode!.color).toBe('rgb(34, 34, 34)');

  await apply(page, { eink: false, glossSize: null, glossColors: null });
  const reset = await readGloss();
  expect(reset!.attr).toBeNull();
  expect(reset!.fontSize).toBeCloseTo(base!.fontSize, 1);
  expect(reset!.color).toBe(base!.color);
});

