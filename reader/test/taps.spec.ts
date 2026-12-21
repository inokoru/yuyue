// `tap` messages (contract §5): only real taps, with the sentence or link under the finger.
import type { Page } from '@playwright/test';
import { test, expect, open, clearMessages, messages, waitMessages, pointOfSentence } from './util';

/** Viewport centre of the first box of `selector`, after bringing it on screen (paginated). */
async function pointOf(page: Page, selector: string): Promise<{ x: number; y: number }> {
  return page.evaluate((sel) => {
    const el = document.querySelector(sel) as HTMLElement;
    if (el.id) (window as any).yy.scrollToAnchor(el.id);
    else {
      // The page its first box is on (a sentence can go on to the next page; a noteref is in none).
      const b = el.getClientRects()[0];
      (window as any).yy.scrollToPage(Math.floor((b.left + scrollX + b.width / 2) / innerWidth));
    }
    const r = el.getClientRects()[0];
    return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
  }, selector);
}

/** Taps posted within `ms` (mouse taps wait out the double-click delay before posting). */
async function tapsAfter(page: Page, ms = 500): Promise<any[]> {
  await page.waitForTimeout(ms);
  return messages(page, 'tap');
}

test('a tap on a sentence reports its index, the point and the viewport size', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  await clearMessages(page);
  const p = await pointOfSentence(page, 2);
  const t0 = await page.evaluate(() => performance.now());
  await page.mouse.click(p.x, p.y);
  const [tap] = await waitMessages(page, 'tap');
  expect(tap).toMatchObject({ type: 'tap', width: 393, height: 852, sentence: 2, link: null });
  expect(Math.abs(tap.x - p.x)).toBeLessThanOrEqual(1);
  expect(Math.abs(tap.y - p.y)).toBeLessThanOrEqual(1);
  // A mouse tap waits out the double-click interval, so a double click is not also a tap.
  const t = await page.evaluate(() => (window as any).__yyT[0]);
  expect(t - t0).toBeGreaterThanOrEqual(250);
});

test('between the lines a tap finds the sentence of that line; in the margin, none', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  const p = await page.evaluate(() => {
    const r = document.querySelector('.s[data-s="1"]')!.getClientRects()[0];
    return { x: r.left + 20, y: r.bottom + 5 };
  });
  const hit = await page.evaluate(({ x, y }) => (document.elementFromPoint(x, y) as Element).closest('.s') === null, p);
  expect(hit, 'the point should be in the gap between two lines').toBe(true);
  await clearMessages(page);
  await page.mouse.click(p.x, p.y);
  expect((await waitMessages(page, 'tap'))[0].sentence).toBe(1);

  await clearMessages(page);
  await page.mouse.click(6, 420);
  expect((await waitMessages(page, 'tap'))[0]).toMatchObject({ sentence: null, link: null, x: 6, y: 420 });
});

test('links: internal and external targets, reported at once, never followed', async ({ page }) => {
  await open(page, 'edge/s/0.html');
  const url = page.url();
  const cases = [
    { sel: 'a[data-yy-target="1#part2"]', link: { target: '1#part2' }, sentence: 15 },
    { sel: 'a[data-yy-external]', link: { external: 'https://example.com/' }, sentence: 15 },
    { sel: 'a.yy-noteref', link: { target: '0#fn1' }, sentence: null },
  ];
  for (const c of cases) {
    const p = await pointOf(page, c.sel);
    await clearMessages(page);
    const t0 = await page.evaluate(() => performance.now());
    await page.mouse.click(p.x, p.y);
    const [tap] = await waitMessages(page, 'tap');
    expect(tap, c.sel).toMatchObject({ link: c.link, sentence: c.sentence });
    const t = await page.evaluate(() => (window as any).__yyT[0]);
    expect(t - t0, c.sel + ': link taps do not wait for a double click').toBeLessThan(200);
    expect(page.url()).toBe(url);
  }
});

test('tapping hexagonal-bracket footnote ref with nested sup reports note metadata cleanly', async ({ page }) => {
  await open(page, 'edge/s/0.html');
  await page.evaluate(() => {
    const p = document.createElement('p');
    p.innerHTML = '<span class="s" data-s="99">这贾雨村原系湖州</span><a href="#" data-yy-target="0#m53" class="yy-noteref"><sup class="calibre6" style="font-size:0.75em;vertical-align:super">〔九〕</sup></a><a href="#" data-yy-target="0#m54" class="yy-noteref"><sup class="calibre6" style="font-size:0.75em;vertical-align:super">[54]</sup></a><span class="s" data-s="99">人氏。</span>';
    document.getElementById('yy-content')!.prepend(p);
    (window as any).yy.relayout();
  });

  // Nested <sup> inside a.yy-noteref must inherit font-size and baseline (not double-shrink/double-raise).
  const supStyle = await page.evaluate(() => {
    const a = document.querySelector('a[data-yy-target="0#m53"]')!;
    const sup = a.querySelector('sup')!;
    const aCs = getComputedStyle(a);
    const supCs = getComputedStyle(sup);
    return { aSize: aCs.fontSize, supSize: supCs.fontSize, supAlign: supCs.verticalAlign };
  });
  expect(supStyle.supSize).toBe(supStyle.aSize);
  expect(supStyle.supAlign).toBe('baseline');

  const p1 = await pointOf(page, 'a[data-yy-target="0#m53"]');
  await clearMessages(page);
  await page.mouse.click(p1.x, p1.y);
  const [tap1] = await waitMessages(page, 'tap');
  expect(tap1).toMatchObject({
    sentence: null,
    link: { target: '0#m53', note: { label: '〔九〕', before: '这贾雨村原系湖州' } },
  });

  // Adjacent note ref excludes preceding .yy-noteref marker text from `before`.
  const p2 = await pointOf(page, 'a[data-yy-target="0#m54"]');
  await clearMessages(page);
  await page.mouse.click(p2.x, p2.y);
  const [tap2] = await waitMessages(page, 'tap');
  expect(tap2).toMatchObject({
    sentence: null,
    link: { target: '0#m54', note: { label: '[54]', before: '这贾雨村原系湖州' } },
  });
});

test('no tap after a drag, a long press or a double click, or while text is selected', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  const p = await pointOfSentence(page, 2);

  await clearMessages(page);
  await page.mouse.move(p.x, p.y);
  await page.mouse.down();
  await page.mouse.move(p.x + 40, p.y + 2, { steps: 5 });
  await page.mouse.up();
  expect(await tapsAfter(page), 'drag').toEqual([]);
  await page.evaluate(() => getSelection()!.removeAllRanges());

  // A small wobble inside the slop is still a tap.
  await clearMessages(page);
  await page.mouse.move(p.x, p.y);
  await page.mouse.down();
  await page.mouse.move(p.x + 3, p.y + 2);
  await page.mouse.up();
  expect((await tapsAfter(page)).length, 'wobble').toBe(1);

  await clearMessages(page);
  await page.mouse.move(p.x, p.y);
  await page.mouse.down();
  await page.waitForTimeout(650);
  await page.mouse.up();
  expect(await tapsAfter(page), 'long press').toEqual([]);

  await clearMessages(page);
  await page.mouse.dblclick(p.x, p.y);
  expect(await tapsAfter(page), 'double click').toEqual([]);

  // With a selection on screen, the next tap only dismisses it.
  await page.evaluate(() => {
    const t = document.querySelector('.s[data-s="1"]')!.firstChild as Text;
    getSelection()!.setBaseAndExtent(t, 0, t, 4);
  });
  await clearMessages(page);
  await page.mouse.click(p.x, p.y);
  expect(await tapsAfter(page), 'selection').toEqual([]);
});

test('a swipe that moved the page is not a tap', async ({ page }) => {
  await open(page, 'beiying/s/0.html', { paging: 'snap' });
  const p = await pointOfSentence(page, 2);
  await clearMessages(page);
  await page.mouse.move(p.x, p.y);
  await page.mouse.down();
  // The scroll view takes the gesture over and pages; the finger lifts where it went down.
  await page.evaluate(() => window.scrollTo(innerWidth, 0));
  await page.mouse.up();
  expect(await tapsAfter(page)).toEqual([]);
});

test('a stale pointerdown without pointerup does not swallow the next primary tap', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  const p = await pointOfSentence(page, 2);
  await clearMessages(page);
  // Simulate WebKit swallowing pointerup/pointercancel for touch #1, followed by touch #2.
  await page.evaluate(({ x, y }) => {
    const el = document.elementFromPoint(x, y) || document.body;
    el.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, isPrimary: true, pointerId: 10, pointerType: 'touch', clientX: x, clientY: y }));
    el.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, isPrimary: true, pointerId: 11, pointerType: 'touch', clientX: x, clientY: y }));
    el.dispatchEvent(new PointerEvent('pointerup', { bubbles: true, isPrimary: true, pointerId: 11, pointerType: 'touch', clientX: x, clientY: y }));
  }, p);
  const [tap] = await waitMessages(page, 'tap');
  expect(tap).toMatchObject({ type: 'tap', sentence: 2 });
});

test('a non-primary second finger still cancels the active tap', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  const p = await pointOfSentence(page, 2);
  await clearMessages(page);
  await page.evaluate(({ x, y }) => {
    const el = document.elementFromPoint(x, y) || document.body;
    el.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, isPrimary: true, pointerId: 20, pointerType: 'touch', clientX: x, clientY: y }));
    el.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, isPrimary: false, pointerId: 21, pointerType: 'touch', clientX: x + 30, clientY: y }));
    el.dispatchEvent(new PointerEvent('pointerup', { bubbles: true, isPrimary: true, pointerId: 20, pointerType: 'touch', clientX: x, clientY: y }));
  }, p);
  expect(await tapsAfter(page, 150)).toEqual([]);
});

test('touch word lookup works in a chapter declared Chinese without waiting for double tap', async ({ page }) => {
  await open(page, 'pride/s/4.html', { lang: 'zh-CN' });
  await page.evaluate(() => {
    window.yy.setLookup(true, false);
    const walker = document.createTreeWalker(document.getElementById('yy-content')!, NodeFilter.SHOW_TEXT);
    for (let text = walker.nextNode() as Text | null; text; text = walker.nextNode() as Text | null) {
      const node = text.parentElement?.closest('.s');
      const at = text.data.search(/[A-Za-z]{2}/);
      if (!node || at < 0) continue;
      const range = document.createRange();
      range.setStart(text, at);
      range.setEnd(text, at + 2);
      const rect = range.getBoundingClientRect();
      if (rect.left < 0 || rect.right > innerWidth || rect.top < 0 || rect.bottom > innerHeight || rect.width === 0) continue;
      const options = { bubbles: true, pointerId: 1, isPrimary: true, pointerType: 'touch', clientX: rect.left + rect.width / 2, clientY: rect.top + rect.height / 2 };
      node.dispatchEvent(new PointerEvent('pointerdown', options));
      node.dispatchEvent(new PointerEvent('pointerup', options));
      return;
    }
    throw new Error('No foreign word visible in the fixture');
  });
  expect(await messages(page, 'tap')).toEqual([expect.objectContaining({ word: expect.objectContaining({ text: expect.stringMatching(/^[A-Za-z]/) }) })]);
});

test('touch selectionchange reports selection even if pointerup is suppressed by WebKit', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  const p = await pointOfSentence(page, 1);
  await clearMessages(page);
  await page.evaluate(({ x, y }) => {
    const el = document.elementFromPoint(x, y) || document.body;
    el.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, isPrimary: true, pointerId: 30, pointerType: 'touch', clientX: x, clientY: y }));
    const t = document.querySelector('.s[data-s="1"]')!.firstChild as Text;
    getSelection()!.setBaseAndExtent(t, 0, t, 4);
    document.dispatchEvent(new Event('selectionchange'));
  }, p);
  const [sel] = await waitMessages(page, 'selection');
  expect(sel.text.length).toBe(4);
});

test('stepMode fires mouse sentence taps immediately without waiting out double-click delay', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  const p = await pointOfSentence(page, 2);

  await page.evaluate(() => (window as any).yy.setStepMode(true));
  await clearMessages(page);
  const t0 = await page.evaluate(() => performance.now());
  await page.mouse.click(p.x, p.y);
  const [tap] = await waitMessages(page, 'tap');
  expect(tap).toMatchObject({ type: 'tap', sentence: 2 });
  const t = await page.evaluate(() => (window as any).__yyT[0]);
  expect(t - t0).toBeLessThan(150);

  // Turning stepMode off restores the double-click guard delay.
  await page.evaluate(() => (window as any).yy.setStepMode(false));
  await page.waitForTimeout(320);
  await clearMessages(page);
  const t1 = await page.evaluate(() => performance.now());
  await page.mouse.click(p.x, p.y);
  await waitMessages(page, 'tap');
  const tOff = await page.evaluate(() => (window as any).__yyT[0]);
  expect(tOff - t1).toBeGreaterThanOrEqual(250);
});

test('step mode distinguishes rapid sentence changes from a double click on one word', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  await page.evaluate(() => (window as any).yy.setStepMode(true));
  const first = await pointOfSentence(page, 1);
  const second = await pointOfSentence(page, 2);
  await clearMessages(page);
  await page.mouse.click(first.x, first.y);
  await page.mouse.click(second.x, second.y);
  await page.mouse.click(second.x, second.y);
  const taps = (await messages(page)).filter(m => m.type === 'tap' || m.type === 'doubleTap');
  expect(taps.map(m => [m.type, m.sentence])).toEqual([['tap', 1], ['tap', 2], ['doubleTap', 2]]);
});

test('rapid clicks on two different foreign words emit a tap on the second word instead of a doubleTap', async ({ page }) => {
  await open(page, 'pride/s/4.html');
  const words = await page.evaluate(() => {
    window.yy.setLookup(true, true);
    const hits: { text: string; x: number; y: number }[] = [];
    const walker = document.createTreeWalker(document.getElementById('yy-content')!, NodeFilter.SHOW_TEXT);
    for (let text = walker.nextNode() as Text | null; text; text = walker.nextNode() as Text | null) {
      if (!text.parentElement?.closest('.s')) continue;
      const re = /[A-Za-z]{4,}/g;
      for (let m = re.exec(text.data); m; m = re.exec(text.data)) {
        const range = document.createRange();
        range.setStart(text, m.index);
        range.setEnd(text, m.index + m[0].length);
        const r = range.getBoundingClientRect();
        if (r.left < 0 || r.right > innerWidth || r.top < 0 || r.bottom > innerHeight || r.width < 10) continue;
        const x = r.left + r.width / 2;
        const y = r.top + r.height / 2;
        if (!hits.length || Math.hypot(x - hits[0].x, y - hits[0].y) > 40) {
          hits.push({ text: m[0], x, y });
          if (hits.length === 2) return hits;
        }
      }
    }
    return hits;
  });
  expect(words.length).toBe(2);

  await clearMessages(page);
  await page.mouse.click(words[0].x, words[0].y);
  await page.waitForTimeout(80);
  await page.mouse.click(words[1].x, words[1].y);
  await page.waitForTimeout(400);
  const all = (await messages(page)).filter(m => m.type === 'tap' || m.type === 'doubleTap');
  expect(all.map(m => m.type)).toEqual(['tap']);
  expect(all[0].word?.text).toBe(words[1].text);

  // Clicking the second word again after the first word's highlight is set still reports the new word in one click.
  await page.evaluate((w) => window.yy.setLooking(w.start, w.end), all[0].word);
  await clearMessages(page);
  await page.mouse.click(words[0].x, words[0].y);
  const [nextTap] = await waitMessages(page, 'tap');
  expect(nextTap.word?.text).toBe(words[0].text);
});

test('touch tap in foreign-book margin or blank line-tail fires immediately without 280ms double-tap delay', async ({ page }) => {
  await open(page, 'pride/s/4.html');
  await page.evaluate(() => window.yy.setLookup(true, true));
  await clearMessages(page);

  const gapPoint = await page.evaluate(() => {
    // Pick a point in the gap between lines (inside body, not directly over a .s element) so
    // sentenceAt() still finds a sentence while target.closest('.s') is null.
    const boxes = Array.from(document.querySelectorAll('.s'))
      .flatMap((el) => Array.from(el.getClientRects()))
      .filter((r) => r.left >= 0 && r.right <= innerWidth && r.top >= 40 && r.bottom <= innerHeight - 40);
    for (const r of boxes) {
      const x = Math.min(innerWidth - 6, r.right + 12);
      const y = r.top + r.height / 2;
      const el = document.elementFromPoint(x, y);
      if (el && !el.closest('.s')) return { x, y };
    }
    return { x: innerWidth - 6, y: Math.round(innerHeight / 2) };
  });

  const elapsed = await page.evaluate(({ x, y }) => {
    const t0 = performance.now();
    const target = document.elementFromPoint(x, y) || document.body;
    target.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, clientX: x, clientY: y, pointerId: 1, pointerType: 'touch', isPrimary: true }));
    target.dispatchEvent(new PointerEvent('pointerup', { bubbles: true, clientX: x, clientY: y, pointerId: 1, pointerType: 'touch', isPrimary: true }));
    const msgs = ((window as unknown as { __yy?: Array<{ type: string }> }).__yy || []).filter((m) => m.type === 'tap');
    return { count: msgs.length, ms: performance.now() - t0 };
  }, gapPoint);

  expect(elapsed.count).toBe(1);
  expect(elapsed.ms).toBeLessThan(100);
});

test('Chinese-to-English <yy-tr> translations support word lookup, highlight, and vocab marks in bilingual and only modes', async ({ page }) => {
  await open(page, 'beiying/s/0.html', { lang: 'zh-CN' });
  const paras = await page.evaluate(() => (window as any).yy.paragraphs());
  expect(paras.length).toBeGreaterThan(0);
  const targetPara = paras[0];
  const enText = 'He drew his sword. The young cultivator gazed across the misty valley!';

  await page.evaluate(
    ({ last, text }) => {
      const y = (window as any).yy;
      y.setLookup(false, false, true);
      y.setVocab(['cultivator', 'valley']);
      y.setTranslations([{ last, text, lang: 'en' }], false);
    },
    { last: targetPara.last, text: enText },
  );

  // Saved vocab words appear dotted inside <yy-tr lang="en">.
  const vocabTexts = await page.evaluate(() => {
    const h = (CSS as any).highlights?.get('yy-vocab');
    if (!h) return [];
    const out: string[] = [];
    for (const r of h) out.push(r.toString());
    return out;
  });
  expect(vocabTexts).toEqual(['cultivator', 'valley']);

  // Click "cultivator" in bilingual mode (where <yy-tr> has user-select: none).
  const wordPos = await page.evaluate(() => {
    const tr = document.querySelector('#yy-content yy-tr')!;
    const t = tr.firstChild as Text;
    const idx = t.data.indexOf('cultivator');
    const r = document.createRange();
    r.setStart(t, idx);
    r.setEnd(t, idx + 'cultivator'.length);
    const box = r.getBoundingClientRect();
    return { x: box.left + box.width / 2, y: box.top + box.height / 2, idx };
  });

  await clearMessages(page);
  await page.mouse.click(wordPos.x, wordPos.y);
  const [tap] = await waitMessages(page, 'tap');
  expect(tap.word).toMatchObject({
    text: 'cultivator',
    start: { s: targetPara.first, o: wordPos.idx, tr: targetPara.last },
    end: { s: targetPara.first, o: wordPos.idx + 'cultivator'.length, tr: targetPara.last },
    sentence: 'The young cultivator gazed across the misty valley!',
    lang: 'en',
  });

  // setLooking highlights the exact word inside <yy-tr>.
  const lookText = await page.evaluate((w: any) => {
    (window as any).yy.setLooking(w.start, w.end);
    const h = (CSS as any).highlights?.get('yy-look');
    if (!h) return null;
    for (const r of h) return r.toString();
    return null;
  }, tap.word);
  expect(lookText).toBe('cultivator');

  // Verify the range-scan fallback works when caretRangeFromPoint/caretPositionFromPoint snaps outside unselectable <yy-tr>.
  const fallbackHit = await page.evaluate(({ x, y }) => {
    const d = document as any;
    const origRange = d.caretRangeFromPoint;
    const origPos = d.caretPositionFromPoint;
    d.caretRangeFromPoint = () => null;
    d.caretPositionFromPoint = () => null;
    try {
      return (window as any).yy.wordAt(x, y);
    } finally {
      d.caretRangeFromPoint = origRange;
      d.caretPositionFromPoint = origPos;
    }
  }, wordPos);
  expect(fallbackHit).toMatchObject({
    text: 'cultivator',
    start: { s: targetPara.first, o: wordPos.idx, tr: targetPara.last },
    end: { s: targetPara.first, o: wordPos.idx + 'cultivator'.length, tr: targetPara.last },
    sentence: 'The young cultivator gazed across the misty valley!',
    lang: 'en',
  });

  // Switch to translation-only mode (仅译文) and tap "sword" via touch.
  await page.evaluate(() => (window as any).yy.setTranslationOnly(true));
  const swordPos = await page.evaluate(() => {
    const tr = document.querySelector('#yy-content yy-tr')!;
    const t = tr.firstChild as Text;
    const idx = t.data.indexOf('sword');
    const r = document.createRange();
    r.setStart(t, idx);
    r.setEnd(t, idx + 'sword'.length);
    const box = r.getBoundingClientRect();
    return { x: box.left + box.width / 2, y: box.top + box.height / 2, idx };
  });

  await clearMessages(page);
  await page.evaluate(({ x, y }) => {
    const el = document.elementFromPoint(x, y) || document.body;
    const opts = { bubbles: true, pointerId: 9, isPrimary: true, pointerType: 'touch', clientX: x, clientY: y };
    el.dispatchEvent(new PointerEvent('pointerdown', opts));
    el.dispatchEvent(new PointerEvent('pointerup', opts));
  }, swordPos);
  const [onlyTap] = await waitMessages(page, 'tap');
  expect(onlyTap.word).toMatchObject({
    text: 'sword',
    start: { s: targetPara.first, o: swordPos.idx, tr: targetPara.last },
    end: { s: targetPara.first, o: swordPos.idx + 'sword'.length, tr: targetPara.last },
    sentence: 'He drew his sword.',
    lang: 'en',
  });

  // Disabling translation lookup via setLookup(false, false, false) suppresses <yy-tr> word hits.
  await page.evaluate(() => (window as any).yy.setLookup(false, false, false));
  await clearMessages(page);
  await page.mouse.click(swordPos.x, swordPos.y);
  const [disabledTap] = await waitMessages(page, 'tap');
  expect(disabledTap.word).toBeNull();

  // Chinese <yy-tr lang="zh-Hans"> with embedded ASCII never triggers word lookup or vocab marks.
  await page.evaluate(
    ({ last }) => {
      const y = (window as any).yy;
      y.setLookup(false, false, true);
      y.setTranslations([{ last, text: '这是一段包含 VIP 词的中文译文。', lang: 'zh-Hans' }], false);
    },
    { last: targetPara.last },
  );
  const zhCheck = await page.evaluate(() => {
    const tr = document.querySelector('#yy-content yy-tr')!;
    const t = tr.firstChild as Text;
    const idx = t.data.indexOf('VIP');
    const r = document.createRange();
    r.setStart(t, idx);
    r.setEnd(t, idx + 3);
    const box = r.getBoundingClientRect();
    return {
      hit: (window as any).yy.wordAt(box.left + box.width / 2, box.top + box.height / 2),
      lookPresent: !!(CSS as any).highlights?.get('yy-look'),
      vocabPresent: !!(CSS as any).highlights?.get('yy-vocab'),
    };
  });
  expect(zhCheck.hit).toBeNull();
  expect(zhCheck.lookPresent).toBe(false);
  expect(zhCheck.vocabPresent).toBe(false);
});

test('tapping and right-clicking a word inside a highlight report both mark and word', async ({ page }) => {
  await open(page, 'gatsby/s/2.html');
  await page.evaluate(() => (window as any).yy.setLookup(true, true, true));

  const target = await page.evaluate(() => {
    const spans = Array.from(document.querySelectorAll('#yy-content .s')) as HTMLElement[];
    for (const s of spans) {
      const idx = Number(s.getAttribute('data-s'));
      const text = s.textContent || '';
      const m = /\b([A-Za-z]{5,})\b/.exec(text);
      if (!m) continue;
      (window as any).yy.scrollToSentence(idx);
      const t = s.firstChild as Text;
      if (!t || t.nodeType !== 3) continue;
      const wIdx = t.data.indexOf(m[1]);
      if (wIdx < 0) continue;
      const r = document.createRange();
      r.setStart(t, wIdx);
      r.setEnd(t, wIdx + m[1].length);
      const box = r.getBoundingClientRect();
      if (box.width > 4 && box.height > 4 && box.left >= 0 && box.right <= innerWidth) {
        return {
          s: idx,
          len: text.length,
          word: m[1],
          x: box.left + box.width / 2,
          y: box.top + box.height / 2,
        };
      }
    }
    throw new Error('No visible English word found in gatsby fixture');
  });

  await page.evaluate(
    ({ s, len }) => {
      (window as any).yy.setMarks([{ id: 'mk-en-1', start: { s, o: 0 }, end: { s, o: len }, style: 'yellow' }]);
    },
    { s: target.s, len: target.len },
  );

  await clearMessages(page);
  await page.mouse.click(target.x, target.y);
  const [tap] = await waitMessages(page, 'tap');
  expect(tap.mark).toBe('mk-en-1');
  expect(tap.word).toMatchObject({ text: target.word });

  await clearMessages(page);
  await page.mouse.click(target.x, target.y, { button: 'right' });
  const [ctx] = await waitMessages(page, 'context');
  expect(ctx.mark).toBe('mk-en-1');
  expect(ctx.word).toMatchObject({ text: target.word });
});

test('tapping an illustration or diagram reports tap.image immediately, ignoring glyphs, tiny icons, and linked images', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  await page.evaluate(async () => {
    const c = document.getElementById('yy-content')!;
    const makePng = (w: number, h: number, fill: string): string => {
      const cv = document.createElement('canvas');
      cv.width = w;
      cv.height = h;
      const ctx = cv.getContext('2d')!;
      ctx.fillStyle = fill;
      ctx.fillRect(0, 0, w, h);
      return cv.toDataURL('image/png');
    };
    const bigSrc = makePng(640, 420, '#336699');
    const tinySrc = makePng(16, 16, '#993333');

    const box = document.createElement('div');
    box.id = 'yy-test-images';
    box.innerHTML = [
      `<figure id="fig-chart"><img id="img-chart" src="${bigSrc}" alt="备选说明" style="width:240px;height:150px;display:block"><figcaption>万物发明流程图</figcaption></figure>`,
      `<p><img id="img-glyph" class="yy-glyph-fit" src="${bigSrc}" style="width:18px;height:18px"> <img id="img-tiny" src="${tinySrc}" style="width:16px;height:16px"></p>`,
      `<p><a id="link-img" href="#" data-yy-target="1#top"><img id="img-in-link" src="${bigSrc}" style="width:120px;height:80px"></a></p>`,
      `<svg id="svg-wrap" viewBox="0 0 640 420" width="220" height="140"><title>包装图</title><image href="${bigSrc}" width="640" height="420"/></svg>`,
      `<svg id="svg-diagram" viewBox="0 0 240 120" width="220" height="110"><title>内联流程图</title><rect x="8" y="8" width="224" height="104" fill="#fff" stroke="#222"/><path d="M24 60 L216 60" stroke="#222" stroke-width="3"/></svg>`,
    ].join('');
    c.prepend(box);
    const imgs = Array.from(box.querySelectorAll('img')) as HTMLImageElement[];
    await Promise.all(imgs.map((img) => img.complete ? Promise.resolve() : new Promise((res) => { img.onload = res; img.onerror = res; })));
    (window as any).yy.relayout();
  });

  // 1. Tapping a normal figure image reports tap.image immediately (no 280ms double-click wait) with figcaption.
  const chartPt = await pointOf(page, '#img-chart');
  await clearMessages(page);
  const t0 = await page.evaluate(() => performance.now());
  await page.mouse.click(chartPt.x, chartPt.y);
  const [chartTap] = await waitMessages(page, 'tap');
  const t1 = await page.evaluate(() => (window as any).__yyT[0]);
  expect(t1 - t0, 'image tap should not wait for double-click timer').toBeLessThan(200);
  expect(chartTap.image).toMatchObject({
    caption: '万物发明流程图',
    naturalWidth: 640,
    naturalHeight: 420,
  });
  expect(chartTap.image.src).toMatch(/^data:image\/png;base64,/);
  expect(chartTap.image.rect.width).toBeGreaterThan(100);
  expect(chartTap.mark).toBeNull();
  expect(chartTap.word).toBeNull();

  // 2. Dragging across the image must not produce a tap.
  await clearMessages(page);
  await page.mouse.move(chartPt.x - 40, chartPt.y);
  await page.mouse.down();
  await page.mouse.move(chartPt.x + 50, chartPt.y, { steps: 5 });
  await page.mouse.up();
  expect(await tapsAfter(page, 180)).toEqual([]);

  // 3. Inline glyph image (.yy-glyph-fit) and tiny 16x16 icon do NOT report tap.image.
  for (const sel of ['#img-glyph', '#img-tiny']) {
    const pt = await pointOf(page, sel);
    await clearMessages(page);
    await page.mouse.click(pt.x, pt.y);
    const [tap] = await waitMessages(page, 'tap');
    expect(tap.image ?? null, sel).toBeNull();
  }

  // 4. Image inside a real link prioritizes the link and sets image: null.
  const linkPt = await pointOf(page, '#img-in-link');
  await clearMessages(page);
  await page.mouse.click(linkPt.x, linkPt.y);
  const [linkTap] = await waitMessages(page, 'tap');
  expect(linkTap.link).toEqual({ target: '1#top' });
  expect(linkTap.image ?? null).toBeNull();

  // 5. <svg><image href="..."/></svg> wrapper extracts the underlying image href.
  const wrapPt = await pointOf(page, '#svg-wrap');
  await clearMessages(page);
  await page.mouse.click(wrapPt.x, wrapPt.y);
  const [wrapTap] = await waitMessages(page, 'tap');
  expect(wrapTap.image).toMatchObject({
    caption: '包装图',
    naturalWidth: 640,
    naturalHeight: 420,
  });
  expect(wrapTap.image.src).toMatch(/^data:image\/png;base64,/);

  // 6. Inline vector <svg> diagram rasterizes to a crisp data URL with its title as caption.
  const diagPt = await pointOf(page, '#svg-diagram');
  await clearMessages(page);
  await page.mouse.click(diagPt.x, diagPt.y);
  const [diagTap] = await waitMessages(page, 'tap');
  expect(diagTap.image).toMatchObject({ caption: '内联流程图' });
  expect(diagTap.image.src).toMatch(/^data:image\/(png;base64|svg\+xml)/);
  expect(diagTap.image.naturalWidth).toBeGreaterThanOrEqual(240);
});
