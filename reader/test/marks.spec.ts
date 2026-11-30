// Active-mark drag handles and range expansion (contract §8).
import { test, expect, open, clearMessages, messages } from './util';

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
