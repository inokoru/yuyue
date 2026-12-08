// Vertical right-to-left writing mode (竖排, writing-mode: vertical-rl).
import { test, expect, open, clearMessages, waitMessages } from './util';

function japaneseVerticalHtml(): string {
  const paras = Array.from(
    { length: 22 },
    (_, i) =>
      `<p><span class="s" data-s="${i + 1}">第${i + 1}段：屋上に申請を出した団体が校内のあちこちで</span><ruby><span class="s" data-s="${i + 1}">対</span><rt>たい</rt><span class="s" data-s="${i + 1}">峙</span><rt>じ</rt></ruby><span class="s" data-s="${i + 1}">し、</span><ruby><span class="s" data-s="${i + 1}">熾</span><rt>し</rt><span class="s" data-s="${i + 1}">烈</span><rt>れつ</rt></ruby><span class="s" data-s="${i + 1}">な争奪戦を繰り広げる。<span style="text-combine-upright:all">25</span>年目の夏。</span></p>`,
  ).join('\n');
  return `<!DOCTYPE html>
<html lang="ja" data-yy-paper="plain" data-yy-mode="paginated" data-yy-writing="vertical" data-yy-paging="snap" data-yy-justify="auto" data-yy-indent="auto" data-yy-compress="0" data-yy-motion="full" style="--yy-fs:18px;--yy-margin:24px;--yy-top:56px;--yy-bottom:88px;--yy-cols:1">
<head><meta charset="utf-8"><link rel="stylesheet" href="/app/reader.css"></head>
<body>
<main id="yy-content" class="yy-section" data-section="0">
  <h2><span class="s" data-s="0">第一章　屋上の対峙</span></h2>
  ${paras}
</main>
<script src="/app/reader.js"></script>
</body></html>`;
}

test('vertical-rl paginates with exact H pitch, right-side ruby, clean overlays, ink, and anchor preservation', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await page.route('**/book/jp-vert/s/0.html*', (route) =>
    route.fulfill({ contentType: 'text/html', body: japaneseVerticalHtml() }),
  );
  await open(page, 'jp-vert/s/0.html');

  const geom = await page.evaluate(() => {
    const se = document.scrollingElement!;
    const y = (window as any).yy;
    const g = y.geometry();
    const cs = getComputedStyle(document.documentElement);
    const ruby = document.querySelector('ruby')!;
    const rt = ruby.querySelector('rt')!;
    const baseRect = ruby.querySelector('.s')!.getBoundingClientRect();
    const rtRect = rt.getBoundingClientRect();
    return {
      writingMode: cs.writingMode,
      pageCount: g.pageCount,
      scrollWidth: se.scrollWidth,
      scrollHeight: se.scrollHeight,
      W: innerWidth,
      H: innerHeight,
      baseRect: { left: baseRect.left, right: baseRect.right, top: baseRect.top, bottom: baseRect.bottom },
      rtRect: { left: rtRect.left, right: rtRect.right, top: rtRect.top, bottom: rtRect.bottom },
      sentencePages: g.sentencePages,
      pageFirstSentence: g.pageFirstSentence,
    };
  });

  expect(geom.writingMode).toBe('vertical-rl');
  expect(geom.pageCount).toBeGreaterThanOrEqual(4);
  expect(geom.scrollWidth).toBe(geom.W);
  expect(geom.scrollHeight).toBe(geom.pageCount * geom.H);
  // Furigana sits to the right of the vertical kanji base.
  expect(geom.rtRect.left).toBeGreaterThanOrEqual(geom.baseRect.right - 1);
  // Monotonic sentencePages across pages.
  for (let i = 1; i < geom.sentencePages.length; i++) {
    expect(geom.sentencePages[i]).toBeGreaterThanOrEqual(geom.sentencePages[i - 1]);
  }

  // Page navigation advances scrollTop by exact multiples of H and visibleTextRanges stays on the active page.
  const nav = await page.evaluate(() => {
    const y = (window as any).yy;
    const ok1 = y.nextPage(false);
    const p1 = y.currentPage();
    const y1 = window.pageYOffset;
    const spans1 = y.visibleTextRanges().spans;
    const ok0 = y.prevPage(false);
    const p0 = y.currentPage();
    const y0 = window.pageYOffset;
    return { ok1, p1, y1, spans1, ok0, p0, y0, H: innerHeight };
  });
  expect(nav.ok1).toBe(true);
  expect(nav.p1).toBe(1);
  expect(nav.y1).toBe(nav.H);
  expect(nav.spans1.length).toBeGreaterThan(0);
  expect(nav.ok0).toBe(true);
  expect(nav.p0).toBe(0);
  expect(nav.y0).toBe(0);

  // Vertical marks (fill + left-side line), active handles, and clean ruby selection.
  const markInfo = await page.evaluate(() => {
    const y = (window as any).yy;
    y.setMarks([
      { id: 'f1', start: { s: 1, o: 0 }, end: { s: 1, o: 12 }, style: 'yellow' },
      { id: 'w1', start: { s: 2, o: 0 }, end: { s: 2, o: 12 }, style: 'wave', note: true },
    ]);
    y.setActiveMark('f1');
    const fillRect = document.querySelector('yy-fills > .yy-yellow')!.getBoundingClientRect();
    const waveRect = document.querySelector('yy-lines > .yy-wave')!.getBoundingClientRect();
    const s2Rect = document.querySelector('.s[data-s="2"]')!.getBoundingClientRect();
    const handleCount = document.querySelectorAll('yy-handle').length;
    const mr = y.markRect('f1');
    return {
      fillW: fillRect.width,
      fillH: fillRect.height,
      waveLeft: waveRect.left,
      waveHeight: waveRect.height,
      s2Left: s2Rect.left,
      handleCount,
      mr,
    };
  });
  expect(markInfo.fillH).toBeGreaterThan(markInfo.fillW);
  expect(markInfo.waveHeight).toBeGreaterThan(20);
  expect(markInfo.waveLeft).toBeLessThanOrEqual(markInfo.s2Left);
  expect(markInfo.handleCount).toBe(2);
  expect(markInfo.mr).not.toBeNull();

  // Selection across furigana in vertical-rl still excludes <rt> text.
  await clearMessages(page);
  await page.evaluate(() => {
    const frags = [...document.querySelectorAll('.s[data-s="1"]')];
    const r = document.createRange();
    r.setStart(frags[4].firstChild!, 0); // 熾
    r.setEnd(frags[6].firstChild!, 1); // な
    const sel = window.getSelection()!;
    sel.removeAllRanges();
    sel.addRange(r);
    document.dispatchEvent(new Event('selectionchange'));
  });
  const [jpSel] = await waitMessages(page, 'selection');
  expect(jpSel.text).toBe('熾烈な');

  // Vertical read-aloud ink line builds vertical bars along columns.
  const inkCheck = await page.evaluate(() => {
    const y = (window as any).yy;
    y.applySettings({ inkStyle: 'line' });
    y.setActive(1, { durationMs: 3000, elapsedMs: 1200, playing: false });
    const bar = document.querySelector('yy-ink > i') as HTMLElement | null;
    const rect = bar?.getBoundingClientRect();
    return { exists: !!bar, w: rect?.width ?? 0, h: rect?.height ?? 0 };
  });
  expect(inkCheck.exists).toBe(true);
  expect(inkCheck.h).toBeGreaterThan(inkCheck.w);

  // Switching vertical -> horizontal -> vertical preserves the reading position.
  const toggleCheck = await page.evaluate(() => {
    const y = (window as any).yy;
    y.scrollToPage(2, false);
    const sBefore = y.currentSentence();
    y.applySettings({ writing: 'horizontal' });
    const horizMode = getComputedStyle(document.documentElement).writingMode;
    const sHoriz = y.currentSentence();
    y.applySettings({ writing: 'vertical' });
    const vertMode = getComputedStyle(document.documentElement).writingMode;
    const sVert = y.currentSentence();
    return { sBefore, horizMode, sHoriz, vertMode, sVert };
  });
  expect(toggleCheck.horizMode).toBe('horizontal-tb');
  expect(toggleCheck.vertMode).toBe('vertical-rl');
  expect(toggleCheck.sBefore).toBeGreaterThan(0);
  expect(Math.abs(toggleCheck.sHoriz - toggleCheck.sBefore)).toBeLessThanOrEqual(2);
  expect(Math.abs(toggleCheck.sVert - toggleCheck.sBefore)).toBeLessThanOrEqual(2);
});
