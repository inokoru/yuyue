// Page geometry (contract §5, §6) across device sizes, font sizes and documents.
import { test, expect, open, checkPaginated, problems, clearMessages, waitMessages, messages } from './util';

const VIEWPORTS = [
  { name: 'iPhone 393', width: 393, height: 852, cols: 1 },
  { name: 'iPhone Pro Max 430', width: 430, height: 932, cols: 1 },
  { name: 'iPad portrait 820', width: 820, height: 1180, cols: 1 },
  { name: 'iPad landscape 1180 x2', width: 1180, height: 820, cols: 2 },
  { name: 'Mac 1280', width: 1280, height: 800, cols: 2 },
];

const DOCS = [
  'beiying/s/0.html', // 背影, TXT import, zh-CN
  'hlm/s/2.html', // 紅樓夢 ch. 1, zh-Hant, long
  'pride/s/4.html', // Pride and Prejudice ch. I, publisher CSS
  'gatsby/s/4.html', // English, long
  'image/s/0.html', // pictures: wide, taller than a page, late
  'edge/s/0.html', // ruby, footnote, links, punctuation runs
];

const FONT_SIZES = [15, 18, 24];

for (const vp of VIEWPORTS) {
  test.describe(vp.name, () => {
    test.use({ viewport: { width: vp.width, height: vp.height } });
    for (const doc of DOCS) {
      test(doc, async ({ page }) => {
        await open(page, doc, { cols: vp.cols });
        if (doc.startsWith('image/')) await waitMessages(page, 'layout', 1); // the late picture
        for (const fs of FONT_SIZES) {
          await page.evaluate((fs) => (window as any).yy.applySettings({ fontSize: fs }), fs);
          const r = await checkPaginated(page);
          expect(r.problems, `fontSize ${fs}`).toEqual([]);
          expect(r.W).toBe(vp.width);

          // Page step: nextPage moves exactly one page width until it reports the end.
          const walk = await page.evaluate(() => {
            const y = (window as any).yy;
            y.scrollToPage(0);
            const xs: number[] = [];
            const pages: number[] = [];
            for (let i = 0; i < 500 && y.nextPage(false); i++) {
              xs.push(scrollX);
              pages.push(y.currentPage());
            }
            const endX = scrollX;
            const atEnd = y.nextPage(false);
            const back: number[] = [];
            for (let i = 0; i < 500 && y.prevPage(false); i++) back.push(scrollX);
            return { xs, pages, endX, atEnd, afterEnd: scrollX, back, atStart: y.prevPage(false), startX: scrollX };
          });
          const n = r.pageCount;
          expect(walk.xs).toEqual(Array.from({ length: n - 1 }, (_, i) => (i + 1) * vp.width));
          expect(walk.pages).toEqual(Array.from({ length: n - 1 }, (_, i) => i + 1));
          expect(walk.atEnd).toBe(false);
          expect(walk.back).toEqual(Array.from({ length: n - 1 }, (_, i) => (n - 2 - i) * vp.width));
          expect(walk.atStart).toBe(false);
          expect(walk.startX).toBe(0);
        }
        expect(await problems(page)).toEqual([]);
      });
    }
  });
}

test('scrollToPage, scrollToSentence and scrollToAnchor return the page they show', async ({ page }) => {
  await open(page, 'hlm/s/2.html');
  const r = await page.evaluate(() => {
    const y = (window as any).yy;
    const g = y.geometry();
    const last = g.pageCount - 1;
    const s = g.pageFirstSentence[3];
    return {
      last,
      clampHigh: [y.scrollToPage(last + 5), scrollX, y.currentPage()],
      clampLow: [y.scrollToPage(-2), scrollX],
      sentence: [y.scrollToSentence(s), g.sentencePages[s], y.currentPage()],
      missing: y.scrollToAnchor('no-such-id'),
    };
  });
  expect(r.clampHigh).toEqual([r.last, r.last * 393, r.last]);
  expect(r.clampLow).toEqual([0, 0]);
  expect(r.sentence[0]).toBe(r.sentence[1]);
  expect(r.sentence[2]).toBe(r.sentence[1]);
  expect(r.missing).toBe(-1);

  await open(page, 'edge/s/1.html');
  const anchor = await page.evaluate(() => {
    const y = (window as any).yy;
    const el = document.getElementById('part2') as HTMLElement;
    const p = y.scrollToAnchor('part2');
    const box = el.getBoundingClientRect();
    return { p, cur: y.currentPage(), onScreen: box.left >= 0 && box.left < innerWidth };
  });
  expect(anchor.p).toBe(anchor.cur);
  expect(anchor.onScreen).toBe(true);
});

test('snap paging: animated page turns post `page`; currentPage reports the target at once', async ({ page }) => {
  await open(page, 'hlm/s/2.html', { paging: 'snap' });
  await clearMessages(page);
  const r = await page.evaluate(() => {
    const y = (window as any).yy;
    const ok = y.nextPage(true);
    return { ok, logical: y.currentPage(), x: scrollX };
  });
  expect(r.ok).toBe(true);
  expect(r.logical).toBe(1);
  const [msg] = await waitMessages(page, 'page');
  expect(msg).toEqual({ type: 'page', page: 1 });
  expect(await page.evaluate(() => scrollX)).toBe(393);
  // The CSS snaps to whole pages.
  expect(await page.evaluate(() => getComputedStyle(document.documentElement).scrollSnapType)).toContain('x');
});

test('rapid snap page turns defer measuring the reading anchor until relayout', async ({ page }) => {
  await page.setViewportSize({ width: 940, height: 680 });
  await open(page, 'hlm/s/2.html', { paging: 'snap' });
  const result = await page.evaluate(() => {
    const y = window.yy;
    const getClientRects = Range.prototype.getClientRects;
    let measurements = 0;
    Range.prototype.getClientRects = function () {
      measurements++;
      return getClientRects.call(this);
    };
    try {
      const turns = [y.nextPage(true), y.nextPage(true), y.nextPage(true), y.prevPage(true)];
      const target = y.currentPage();
      const turnMeasurements = measurements;
      const { sentencePages } = y.geometry();
      const sentence = sentencePages.indexOf(target);
      y.applySettings({ fontSize: 26 });
      const anchor = y.anchor();
      return {
        turns,
        target,
        turnMeasurements,
        sentence,
        anchorSentence: anchor?.s,
        page: y.currentPage(),
        sentencePage: y.geometry().sentencePages[sentence],
      };
    } finally {
      Range.prototype.getClientRects = getClientRects;
    }
  });
  expect(result.turns).toEqual([true, true, true, true]);
  expect(result.target).toBe(2);
  expect(result.turnMeasurements).toBe(0);
  expect(result.sentence).toBeGreaterThanOrEqual(0);
  expect(result.anchorSentence).toBe(result.sentence);
  expect(result.page).toBe(result.sentencePage);
});

test('native paging: no snapping, page turns are always instant, no `page` messages', async ({ page }) => {
  await open(page, 'hlm/s/2.html', { paging: 'native' });
  await clearMessages(page);
  const r = await page.evaluate(() => {
    const y = (window as any).yy;
    const ok = y.nextPage(true);
    const x1 = scrollX;
    y.scrollToPage(4, true);
    return { ok, x1, x4: scrollX, snap: getComputedStyle(document.documentElement).scrollSnapType };
  });
  expect(r).toMatchObject({ ok: true, x1: 393, x4: 4 * 393 });
  expect(r.snap === 'none' || r.snap === '').toBe(true);
  await page.waitForTimeout(400);
  expect(await messages(page, 'page')).toEqual([]);
});

test('late pictures re-lay out and post `layout`', async ({ page }) => {
  await open(page, 'image/s/0.html');
  const before = (await messages(page, 'ready'))[0];
  const late = await page.evaluate(() => (document.querySelector('img[src*="late"]') as HTMLImageElement).complete);
  expect(late, 'the late picture should still be loading at `ready`').toBe(false);
  const [layout] = await waitMessages(page, 'layout');
  expect(layout.pageCount).toBeGreaterThanOrEqual(before.pageCount);
  expect((await checkPaginated(page)).problems).toEqual([]);
});

test('picture-only sections are one centred page', async ({ page }) => {
  for (const doc of ['pride/s/0.html', 'hlm/s/0.html']) {
    await open(page, doc);
    await page.waitForFunction(() => {
      const pic = document.querySelector('#yy-content img, #yy-content svg');
      if (!pic) return false;
      return pic.tagName !== 'IMG' || ((pic as HTMLImageElement).complete && (pic as HTMLImageElement).naturalWidth > 0);
    });
    const r = await page.evaluate(() => {
      const pic = document.querySelector('#yy-content img, #yy-content svg') as Element;
      const b = pic.getBoundingClientRect();
      return { pages: (window as any).yy.geometry().pageCount, kind: document.documentElement.getAttribute('data-yy-kind'), mid: b.left + b.width / 2, w: b.width, h: b.height };
    });
    expect(r.kind, doc).toBe('image');
    expect(r.pages, doc).toBe(1);
    expect(Math.abs(r.mid - 393 / 2), doc).toBeLessThan(2);
    expect(r.w, doc).toBeGreaterThan(100);
    expect((await checkPaginated(page)).problems, doc).toEqual([]);
  }
});

test('scrolled mode: pages are viewport-high slices and the document scrolls vertically', async ({ page }) => {
  await open(page, 'hlm/s/2.html', { mode: 'scrolled' });
  const r = await page.evaluate(() => {
    const y = (window as any).yy;
    const g = y.geometry();
    const se = document.scrollingElement as Element;
    // sentencePages: page = floor(top of the sentence / viewport height)
    let bad = 0;
    for (let s = 0; s < g.sentencePages.length; s++) {
      const el = document.querySelector('.s[data-s="' + s + '"]') as Element;
      const box = el.getClientRects()[0];
      if (box && Math.floor((box.top + scrollY + box.height / 2) / innerHeight) !== g.sentencePages[s]) bad++;
    }
    return { pageCount: g.pageCount, sh: se.scrollHeight, sw: se.scrollWidth, H: innerHeight, bad };
  });
  expect(r.sw).toBe(393);
  expect(r.sh).toBeGreaterThan(r.H * 5);
  expect(r.pageCount).toBe(Math.ceil((r.sh - 1) / r.H));
  expect(r.bad).toBe(0);
});

test('`ready` waits for web fonts, but not for pictures', async ({ page }) => {
  // The font file is answered (404) after 900ms; the page must be measured with it settled.
  await open(page, 'font/s/0.html', { font: '"YY Slow", serif' });
  const t = await page.evaluate(() => ({
    ready: (window as any).__yyT[(window as any).__yy.findIndex((m: any) => m.type === 'ready')],
    status: (document as any).fonts.status,
  }));
  expect(t.ready).toBeGreaterThan(850);
  expect(t.status).toBe('loaded');
  // A slow picture does not hold `ready` back (WebKit's fonts.ready waits for the load event).
  await open(page, 'image/s/0.html');
  const r = await page.evaluate(() => ({
    ready: (window as any).__yyT[(window as any).__yy.findIndex((m: any) => m.type === 'ready')],
    late: (document.querySelector('img[src*="late"]') as HTMLImageElement).complete,
  }));
  expect(r.late).toBe(false);
  expect(r.ready).toBeLessThan(1200);
});

test('late opening cover image stays visible on Page 0 instead of flashing and jumping to Page 1', async ({ page }) => {
  const coverSvg = `<svg xmlns="http://www.w3.org/2000/svg" width="600" height="1300"><rect width="600" height="1300" fill="#468"/></svg>`;
  const customHtml = `<!DOCTYPE html>
<html lang="zh-CN" data-yy-paper="plain" data-yy-mode="paginated" data-yy-paging="snap"
      data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="1" data-yy-motion="full"
      style="--yy-fs:18px;--yy-margin:24px;--yy-top:56px;--yy-bottom:88px;--yy-cols:1">
<head>
<meta charset="utf-8">
<style>
  .cover-wrap img { display: block; margin: 0 auto; }
</style>
<link rel="stylesheet" href="/app/reader.css">
</head>
<body>
<main id="yy-content" class="yy-section" data-section="0">
  <div class="cover-wrap"><img id="cover-img" src="../r/slow-cover.svg" alt=""></div>
  <p><span class="s" data-s="0">这是封面下方紧接着的正文第一句，图片加载完成后绝不能跳过去导致封面闪一下消失。</span></p>
  <p><span class="s" data-s="1">这是第二段正文内容，用来撑开后续页面。</span></p>
</main>
<script src="/app/reader.js"></script>
</body>
</html>`;

  await page.route('**/book/cover-flash/s/0.html*', (route) =>
    route.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: customHtml }),
  );
  await page.route('**/book/cover-flash/r/slow-cover.svg*', async (route) => {
    await new Promise((r) => setTimeout(r, 150));
    await route.fulfill({
      status: 200,
      contentType: 'image/svg+xml',
      headers: { 'Cache-Control': 'no-store' },
      body: coverSvg,
    });
  });

  // Paginated: must stay on Page 0 showing the cover after the late image triggers relayout.
  await open(page, 'cover-flash/s/0.html');
  const [layout] = await waitMessages(page, 'layout');
  expect(layout.pageCount).toBeGreaterThanOrEqual(2);
  expect(layout.sentencePages[0]).toBeGreaterThanOrEqual(1);
  expect(await page.evaluate(() => (window as any).yy.currentPage())).toBe(0);
  expect(await page.evaluate(() => window.pageXOffset)).toBe(0);

  // Scrolled: must stay at scrollY == 0 showing the cover too.
  await open(page, 'cover-flash/s/0.html', { mode: 'scrolled' });
  await waitMessages(page, 'layout');
  expect(await page.evaluate(() => window.pageYOffset)).toBe(0);
});

test('tall opening picture right after chapter heading fits on Page 0 without blank page or trailing spillover', async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 780 });
  const tallSvg = `<svg xmlns="http://www.w3.org/2000/svg" width="400" height="800" viewBox="0 0 400 800"><rect width="400" height="800" fill="#468cbe"/></svg>`;
  const customHtml = `<!DOCTYPE html>
<html lang="zh-CN" data-yy-paper="plain" data-yy-mode="paginated" data-yy-paging="native"
      data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="1" data-yy-motion="full"
      style="--yy-fs:20px;--yy-margin:24px;--yy-top:68px;--yy-bottom:88px;--yy-cols:1">
<head>
<meta charset="utf-8">
<link rel="stylesheet" href="/app/reader.css">
</head>
<body>
<main id="yy-content" class="yy-section" data-section="0">
  <h1><span class="s" data-s="0">至情鸟</span></h1>
  <div class="yy-meta">读 1 分钟 · 听 1 分钟</div>
  <p><img id="bird" src="../r/bird.svg" alt="至情鸟"></p>
</main>
<script src="/app/reader.js"></script>
</body>
</html>`;

  await page.route('**/book/open-pic/s/0.html*', (route) =>
    route.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: customHtml }),
  );
  await page.route('**/book/open-pic/r/bird.svg*', (route) =>
    route.fulfill({ status: 200, contentType: 'image/svg+xml', body: tallSvg }),
  );

  await open(page, 'open-pic/s/0.html');
  // `open()` resolves at `ready` before `<img>` finishes decoding; wait for image load + relayout (`fitPictures`).
  await page.waitForFunction(() => {
    const img = document.getElementById('bird') as HTMLImageElement | null;
    return !!img && img.complete && img.naturalHeight > 0;
  });
  await expect
    .poll(
      () =>
        page.evaluate(() => {
          const g = (window as any).yy.geometry();
          const img = document.getElementById('bird')!;
          const r = img.getBoundingClientRect();
          return {
            pageCount: g.pageCount,
            fitted: img.classList.contains('yy-open-pic'),
            onPage0: r.left >= 24 && r.left + r.width <= 360 - 24 + 1,
          };
        }),
      { timeout: 3000 },
    )
    .toEqual({ pageCount: 1, fitted: true, onPage0: true });
  const imgBox = await page.evaluate(() => {
    const r = document.getElementById('bird')!.getBoundingClientRect();
    return { x: r.left, y: r.top, w: r.width, h: r.height };
  });
  expect(imgBox.x).toBeGreaterThanOrEqual(24);
  expect(imgBox.x + imgBox.w).toBeLessThanOrEqual(360 - 24 + 1);
  expect(imgBox.h).toBeGreaterThan(200);
});

test('zero/tiny initial viewport defers pagination without exploding markers and recovers on resize', async ({ page }) => {
  await page.setViewportSize({ width: 1, height: 1 });
  await page.goto('/book/hlm/s/2.html?paging=native', { waitUntil: 'domcontentloaded' });
  await page.waitForTimeout(250);

  const before = await page.evaluate(() => ({
    hasYy: typeof (window as any).yy === 'object',
    readyAttr: document.documentElement.hasAttribute('data-yy-ready'),
    markers: document.querySelectorAll('yy-page').length,
    pw: getComputedStyle(document.documentElement).getPropertyValue('--yy-pw').trim(),
    readyCount: (window as any).__yy.filter((m: any) => m.type === 'ready').length,
  }));
  expect(before).toEqual({
    hasYy: true,
    readyAttr: false,
    markers: 0,
    pw: '',
    readyCount: 0,
  });

  await page.setViewportSize({ width: 393, height: 852 });
  const [ready] = await waitMessages(page, 'ready', 1, 5000);
  expect(ready.pageWidth).toBe(393);
  expect(ready.pageHeight).toBe(852);
  expect(ready.pageCount).toBeGreaterThan(1);
  expect(ready.pageCount).toBeLessThan(200);

  const checked = await checkPaginated(page);
  expect(checked.problems).toEqual([]);
  expect(checked.W).toBe(393);

  // A transient collapse to 1x1 after ready must not overwrite layout to 1px columns.
  await page.setViewportSize({ width: 1, height: 1 });
  await page.waitForTimeout(150);
  const collapsed = await page.evaluate(() => ({
    pw: document.documentElement.style.getPropertyValue('--yy-pw').trim(),
    markers: document.querySelectorAll('yy-page').length,
  }));
  expect(collapsed.pw).toBe('393px');
  expect(collapsed.markers).toBe(ready.pageCount);

  await page.setViewportSize({ width: 393, height: 852 });
  await page.waitForTimeout(100);
  expect((await checkPaginated(page)).problems).toEqual([]);
});
