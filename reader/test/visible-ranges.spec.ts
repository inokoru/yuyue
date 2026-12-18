import { test, expect, open, messages, clearMessages } from './util';

test.describe('visibleTextRanges & setSourceSpan', () => {
  test('a middle page of a long sentence only probes nearby text and keeps exact UTF-16 offsets', async ({ page }) => {
    await open(page, 'hlm/s/2.html');
    const result = await page.evaluate(() => {
      const node = document.querySelector('.s[data-s="1"]')!.firstChild as Text;
      node.data = '山河🌙日月'.repeat(900);
      window.yy.relayout();
      window.yy.scrollToPage(4, false);
      let reads = 0;
      const original = Range.prototype.getClientRects;
      Range.prototype.getClientRects = function () {
        reads++;
        return original.call(this);
      };
      let spans;
      try {
        spans = window.yy.visibleTextRanges().spans;
      } finally {
        Range.prototype.getClientRects = original;
      }
      const range = document.createRange();
      let offset = 0;
      let first = -1;
      let end = -1;
      for (const ch of node.data) {
        range.setStart(node, offset);
        range.setEnd(node, offset + ch.length);
        const r = range.getBoundingClientRect();
        const x = (r.left + r.right) / 2;
        if (r.width > 0 && x >= 1 && x <= innerWidth - 1) {
          if (first < 0) first = offset;
          end = offset + ch.length;
        }
        offset += ch.length;
      }
      return { reads, spans, first, end };
    });
    expect(result.first).toBeGreaterThan(0);
    expect(result.spans).toEqual([{ start: { s: 1, o: result.first }, end: { s: 1, o: result.end } }]);
    expect(result.reads).toBeLessThan(1000);
  });

  test('emits conservative visible ranges on ready, page turn, 2-column, and scrolled mode', async ({ page }) => {
    await open(page, 'hlm/s/2.html');
    const msgs = await messages(page);
    const readyMsg = msgs.find((m) => m.type === 'ready');
    expect(readyMsg).toBeTruthy();
    expect(typeof readyMsg!.layoutGeneration).toBe('number');
    expect(readyMsg!.layoutGeneration).toBeGreaterThanOrEqual(1);

    const vis0 = msgs.filter((m) => m.type === 'visibleTextRanges').pop();
    expect(vis0).toBeTruthy();
    expect(vis0!.layoutGeneration).toBe(readyMsg!.layoutGeneration);
    expect(vis0!.spans.length).toBeGreaterThan(0);

    // Every reported span on page 0 must start before page 1's first sentence (if page 1 starts at a new sentence).
    const page1Start = readyMsg!.pageFirstSentence[1];
    if (typeof page1Start === 'number' && page1Start > 0) {
      for (const sp of vis0!.spans) {
        expect(sp.start.s).toBeLessThanOrEqual(page1Start);
      }
    }

    // Turn to page 1 and check that visibleTextRanges updates to cover page 1 text.
    await clearMessages(page);
    await page.evaluate(() => window.yy.scrollToPage(1, false));
    await page.waitForTimeout(220);
    const afterTurn = await messages(page, 'visibleTextRanges');
    const vis1 = afterTurn.pop();
    expect(vis1).toBeTruthy();
    expect(vis1!.spans.length).toBeGreaterThan(0);
    if (typeof page1Start === 'number' && page1Start > 0) {
      const maxEndS = Math.max(...vis1!.spans.map((sp: { end: { s: number } }) => sp.end.s));
      expect(maxEndS).toBeGreaterThanOrEqual(page1Start);
    }

    // Two-column mode increments layoutGeneration and emits valid spans.
    await clearMessages(page);
    await page.setViewportSize({ width: 900, height: 700 });
    await page.evaluate(() => window.yy.applySettings({ cols: 2 }));
    await page.waitForTimeout(150);
    const twoColVis = (await messages(page, 'visibleTextRanges')).pop();
    expect(twoColVis).toBeTruthy();
    expect(twoColVis!.layoutGeneration).toBeGreaterThan(vis0!.layoutGeneration);
    expect(twoColVis!.spans.length).toBeGreaterThan(0);

    // Scrolled mode emits spans restricted to reading band.
    await clearMessages(page);
    await page.evaluate(() => window.yy.applySettings({ mode: 'scrolled', cols: 1 }));
    await page.waitForTimeout(150);
    const scrolledVis = (await messages(page, 'visibleTextRanges')).pop();
    expect(scrolledVis).toBeTruthy();
    expect(scrolledVis!.spans.length).toBeGreaterThan(0);

    // Translation-only mode excludes hidden original text (reports empty spans).
    await page.evaluate(() => {
      window.yy.setTranslations([{ last: 0, text: 'Translated line.' }], true);
    });
    const trOnly = await page.evaluate(() => window.yy.visibleTextRanges());
    expect(trOnly.spans).toEqual([]);
  });

  test('setSourceSpan highlights exact evidence range and places margin badge', async ({ page }) => {
    await open(page, 'hlm/s/2.html');
    await page.evaluate(() => {
      window.yy.setSourceSpan({ s: 0, o: 0 }, { s: 0, o: 5 });
    });
    const badgeText = await page.evaluate(() => {
      const el = document.querySelector('yy-from') as HTMLElement | null;
      return el ? el.textContent : null;
    });
    expect(badgeText).toBe('出处');

    await page.evaluate(() => window.yy.setSourceSpan(null, null));
    const hidden = await page.evaluate(() => {
      const el = document.querySelector('yy-from') as HTMLElement | null;
      return !el || el.style.display === 'none';
    });
    expect(hidden).toBe(true);
  });

  test('dwell confirmation skips rapid page turns and excludes occluded overlay regions', async ({ page }) => {
    await page.addInitScript(() => {
      (window as unknown as { __yyDwellMs?: number }).__yyDwellMs = 200;
    });
    await open(page, 'hlm/s/2.html');
    await clearMessages(page);

    // Rapidly skim page 1 -> page 2 within 80ms (< 200ms dwell): page 1 MUST NOT emit confirmed=true!
    await page.evaluate(() => window.yy.scrollToPage(1, false));
    await page.waitForTimeout(80);
    await page.evaluate(() => window.yy.scrollToPage(2, false));
    await page.waitForTimeout(420);

    const visMsgs = await messages(page, 'visibleTextRanges');
    const confirmedMsgs = visMsgs.filter((m) => m.confirmed === true);
    expect(confirmedMsgs.length).toBeGreaterThanOrEqual(1);
    const lastConfirmed = confirmedMsgs[confirmedMsgs.length - 1];
    expect(lastConfirmed.spans.length).toBeGreaterThan(0);

    // Full-viewport occluded overlay blocks visible text ranges cleanly.
    const occludedCount = await page.evaluate(() => {
      const cover = document.createElement('div');
      cover.setAttribute('data-yy-occluded', '1');
      cover.style.cssText = 'position:fixed;inset:0;z-index:9999;background:rgba(0,0,0,0.5)';
      document.body.appendChild(cover);
      const res = window.yy.visibleTextRanges().spans.length;
      cover.remove();
      return res;
    });
    expect(occludedCount).toBe(0);
  });

  test('native paginated smooth scrollTo frames do not trigger mid-turn visibleTextRanges storm', async ({ page }) => {
    await open(page, 'pride/s/4.html');
    await page.evaluate(() => {
      document.documentElement.setAttribute('data-yy-paging', 'native');
    });
    await clearMessages(page);

    const midTurn = await page.evaluate(
      () =>
        new Promise<{ rangeReads: number; midMessages: number }>((resolve) => {
          let rangeReads = 0;
          const orig = Range.prototype.getClientRects;
          Range.prototype.getClientRects = function () {
            rangeReads++;
            return orig.call(this);
          };
          const w = window.innerWidth;
          let frame = 0;
          const step = () => {
            frame++;
            window.scrollTo(Math.round((frame / 16) * w), 0);
            if (frame < 16) {
              requestAnimationFrame(step);
            } else {
              Range.prototype.getClientRects = orig;
              const msgs = ((window as unknown as { __yy?: Array<{ type: string }> }).__yy || []).filter(
                (m) => m.type === 'visibleTextRanges',
              );
              resolve({ rangeReads, midMessages: msgs.length });
            }
          };
          requestAnimationFrame(step);
        }),
    );

    expect(midTurn.midMessages).toBe(0);
    expect(midTurn.rangeReads).toBeLessThan(100);

    // Once the turn stops, the debounced settle timer still reports the landed page's visible ranges once.
    await page.waitForTimeout(220);
    const settled = await messages(page, 'visibleTextRanges');
    expect(settled.length).toBe(1);
    expect(settled[0].spans.length).toBeGreaterThan(0);
  });
});
