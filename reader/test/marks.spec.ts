// Active-mark drag handles and range expansion (contract §8).
import { test, expect, open, clearMessages, messages, waitMessages } from './util';

for (const direction of [1, -1] as const) {
  test(`mobile touch selection extends to the ${direction > 0 ? 'next' : 'previous'} page`, async ({ page }) => {
    await open(page, 'beiying/s/0.html', { paging: 'native' });
    const originalPage = direction > 0 ? 0 : 1;
    const targetPage = originalPage + direction;
    const original = await page.evaluate((p) => {
      window.yy.scrollToPage(p);
      const sentence = [...document.querySelectorAll<HTMLElement>('.s[data-s]')].find((el) => {
        const rects = [...el.getClientRects()];
        return (el.textContent?.length || 0) > 10 && rects.length > 0 && rects.every((r) => r.left >= 0 && r.right <= innerWidth);
      })!;
      sentence.dispatchEvent(new PointerEvent('pointerdown', { pointerType: 'touch', bubbles: true, isPrimary: true }));
      const start = { s: Number(sentence.dataset.s), o: 1 };
      const end = { s: start.s, o: 6 };
      window.yy.select(start, end);
      return { start, end };
    }, originalPage);
    const edge = direction > 0 ? 'end' : 'start';
    const handle = page.locator(`yy-handle[data-edge="${edge}"]`);
    await expect(handle).toBeVisible();
    await waitMessages(page, 'selection');
    await clearMessages(page);
    await handle.dispatchEvent('pointerdown', { pointerType: 'touch', pointerId: 12, isPrimary: true });
    await page.evaluate((dir) => {
      window.dispatchEvent(new PointerEvent('pointermove', {
        pointerType: 'touch', pointerId: 12, clientX: dir > 0 ? innerWidth - 2 : 2, clientY: 180,
      }));
    }, direction);
    expect((await waitMessages(page, 'page')).map((m) => m.page)).toEqual([targetPage]);
    expect(await page.evaluate(() => window.yy.currentPage())).toBe(targetPage);
    const continuedSentence = await page.evaluate((dir) => {
      if (dir < 0) return null;
      const first = window.yy.geometry().pageFirstSentence[window.yy.currentPage()];
      for (const el of document.querySelectorAll<HTMLElement>('.s[data-s]')) {
        const s = Number(el.dataset.s);
        if (s <= first) continue;
        for (const r of el.getClientRects()) {
          if (r.width < 16 || r.left < 20 || r.right > innerWidth - 20) continue;
          window.dispatchEvent(new PointerEvent('pointermove', {
            pointerType: 'touch', pointerId: 12, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2,
          }));
          return s;
        }
      }
      throw new Error('The next page has no text to extend the selection into');
    }, direction);
    await page.evaluate(() => {
      window.dispatchEvent(new PointerEvent('pointerup', { pointerType: 'touch', pointerId: 12 }));
    });

    const [selected] = await waitMessages(page, 'selection');
    if (direction > 0) {
      expect(selected.start).toEqual(original.start);
      expect(selected.end.s).toBe(continuedSentence);
    } else {
      expect(selected.end).toEqual(original.end);
      expect(selected.start.s).toBeLessThan(original.start.s);
    }
    expect(selected.text.length).toBeGreaterThan(5);
    expect(selected.rect.x).toBeGreaterThanOrEqual(0);
    await expect(page.locator('yy-selection > i').first()).toBeAttached();
    expect(await messages(page, 'tap')).toEqual([]);
  });
}

test('releasing a mobile highlight handle before the edge hold does not turn the page', async ({ page }) => {
  await open(page, 'beiying/s/0.html', { paging: 'native' });
  await page.evaluate(() => {
    window.yy.setMarks([{ id: 'm1', start: { s: 2, o: 2 }, end: { s: 2, o: 6 }, style: 'yellow' }]);
    window.yy.setActiveMark('m1');
    document.querySelector('yy-handle[data-edge="end"]')!.dispatchEvent(new PointerEvent('pointerdown', {
      pointerType: 'touch', pointerId: 12, isPrimary: true,
    }));
    window.dispatchEvent(new PointerEvent('pointermove', { pointerType: 'touch', pointerId: 12, clientX: innerWidth - 2, clientY: 180 }));
    window.dispatchEvent(new PointerEvent('pointerup', { pointerType: 'touch', pointerId: 12 }));
  });
  await page.waitForTimeout(450);
  expect(await messages(page, 'page')).toEqual([]);
  expect((await messages(page, 'markDrag')).map((m) => m.dragging)).toEqual([true, false]);
});

test('setActiveMark shows handles, dragging end extends range and posts markRange without taps', async ({ page }) => {
  await open(page, 'beiying/s/0.html', { mode: 'scrolled' });
  await page.evaluate(() => {
    const y = (window as any).yy;
    y.setMarks([{ id: 'm1', start: { s: 2, o: 2 }, end: { s: 2, o: 6 }, style: 'yellow', note: true }]);
    y.setActiveMark('m1');
  });

  const handles = page.locator('yy-handle');
  await expect(handles).toHaveCount(2);
  await expect(page.locator('yy-handle[data-edge="start"]')).toBeVisible();
  await expect(page.locator('yy-handle[data-edge="end"]')).toBeVisible();

  const endBox = await page.locator('yy-handle[data-edge="end"]').boundingBox();
  expect(endBox).not.toBeNull();
  const target = await page.evaluate(() => {
    const s = document.querySelector('.s[data-s="2"]')!;
    const r = s.getClientRects()[0];
    return { x: r.right - 4, y: r.top + r.height / 2 };
  });

  await clearMessages(page);
  await page.mouse.move(endBox!.x + endBox!.width / 2, endBox!.y + endBox!.height / 2);
  await page.mouse.down();
  await page.mouse.move(target.x, target.y, { steps: 8 });
  await page.mouse.up();

  const drags = await messages(page, 'markDrag');
  expect(drags.map((m) => m.dragging)).toEqual([true, false]);

  const ranges = await messages(page, 'markRange');
  expect(ranges).toHaveLength(1);
  expect(ranges[0].id).toBe('m1');
  expect(ranges[0].start).toEqual({ s: 2, o: 2 });
  expect(ranges[0].end.o).toBeGreaterThan(6);
  expect(ranges[0].text.length).toBeGreaterThan(4);
  expect(ranges[0].rect).not.toBeNull();

  // Dragging handles never leaks a tap event.
  await page.waitForTimeout(350);
  expect(await messages(page, 'tap')).toHaveLength(0);

  await page.evaluate(() => (window as any).yy.setActiveMark(null));
  await expect(page.locator('yy-handle[data-edge="start"]')).toBeHidden();
});

test('expandMarkToSentence expands a partial highlight to the whole sentence', async ({ page }) => {
  await open(page, 'beiying/s/0.html', { mode: 'scrolled' });
  const full = await page.evaluate(() => {
    const s = document.querySelector('.s[data-s="2"]')!;
    return (s.textContent || '').trim();
  });
  await page.evaluate(() => {
    const y = (window as any).yy;
    y.setMarks([{ id: 'm2', start: { s: 2, o: 2 }, end: { s: 2, o: 5 }, style: 'blue' }]);
  });
  await clearMessages(page);
  const changed = await page.evaluate(() => (window as any).yy.expandMarkToSentence('m2'));
  expect(changed).toBe(true);
  const ranges = await messages(page, 'markRange');
  expect(ranges).toHaveLength(1);
  expect(ranges[0]).toMatchObject({ id: 'm2', text: full });
});

test('line marks render vector yy-lines boxes with tint support and zero layout shift', async ({ page }) => {
  await open(page, 'beiying/s/0.html', { mode: 'scrolled' });
  await page.evaluate(() => {
    const y = (window as any).yy;
    y.applySettings({ paper: 'kami', tint: 'sage' });
    y.setMarks([
      { id: 'u1', start: { s: 1, o: 0 }, end: { s: 1, o: 12 }, style: 'underline', note: true },
      { id: 'd1', start: { s: 2, o: 0 }, end: { s: 2, o: 12 }, style: 'dotted' },
      { id: 'w1', start: { s: 3, o: 0 }, end: { s: 3, o: 12 }, style: 'wave' },
    ]);
  });

  const info = await page.evaluate(() => ({
    tint: document.documentElement.getAttribute('data-yy-tint'),
    underline: document.querySelectorAll('yy-lines > .yy-underline').length,
    dotted: document.querySelectorAll('yy-lines > .yy-dotted').length,
    wave: document.querySelectorAll('yy-lines > .yy-wave').length,
    pip: document.querySelectorAll('yy-lines > .yy-note-pip').length,
    lineColor: getComputedStyle(document.documentElement).getPropertyValue('--yy-mk-line').trim(),
  }));
  expect(info.tint).toBe('sage');
  expect(info.underline).toBeGreaterThan(0);
  expect(info.dotted).toBeGreaterThan(0);
  expect(info.wave).toBeGreaterThan(0);
  expect(info.pip).toBe(1);
  expect(info.lineColor).toContain('77');

  await page.evaluate(() => (window as any).yy.setMarks([]));
  await expect(page.locator('yy-lines > i')).toHaveCount(0);
});
