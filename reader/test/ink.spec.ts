import { test, expect, open } from './util';

test('word timing survives seeks and reflow and stays with its sentence', async ({ page }) => {
  await page.route('**/book/timing/s/0.html', (route) => route.fulfill({
    contentType: 'text/html',
    body: `<!DOCTYPE html><meta charset="utf-8"><link rel="stylesheet" href="/app/reader.css">
      <main id="yy-content"><p><span class="s" data-s="0">A<b>😀</b></span><i>#</i><span class="s" data-s="0">𝄞<em>月</em>X</span></p>
      <p><span class="s" data-s="1">Hello</span></p></main><script src="/app/reader.js"></script>`,
  }));
  await open(page, 'timing/s/0.html');
  const result = await page.evaluate(() => {
    const y = (window as any).yy;
    const timing = [0, 0, 2, 200, 4, 400];
    const set = (s: number, elapsedMs: number, words?: number[] | null) =>
      y.setActive(s, { durationMs: 500, playing: false, elapsedMs, words });
    const current = () => Array.from(CSS.highlights.get('yy-word') ?? [])[0] as Range | undefined;
    set(0, 0, timing);
    const first = current();
    set(0, 200, timing.slice());
    const second = current()?.toString();
    set(0, 450);
    const last = current()?.toString();
    set(0, 0, timing.slice());
    const reused = first === current();
    set(0, 300, [0, 0, 2, 300]);
    y.relayout();
    const afterLayout = current()?.toString();
    set(1, 0);
    const nextHasWord = !!current();
    set(0, 0, timing);
    set(0, 0, null);
    y.relayout();
    return { first: first?.toString(), second, last, reused, afterLayout, nextHasWord,
      cleared: !current() && !document.querySelector('.yy-ink-lite') };
  });
  expect(result).toEqual({ first: 'A😀', second: '𝄞月', last: 'X', reused: true, afterLayout: '𝄞月X',
    nextHasWord: false, cleared: true });
});

test('all five read-aloud highlight styles switch cleanly, default to text, and adapt to dark papers', async ({ page }) => {
  await page.route('**/book/inkstyles/s/0.html', (route) => route.fulfill({
    contentType: 'text/html',
    body: `<!DOCTYPE html><meta charset="utf-8"><link rel="stylesheet" href="/app/reader.css">
      <main id="yy-content"><p><span class="s" data-s="0">他说：“我买几个橘子去。</span><span class="s" data-s="1">你就在此地，不要走动。”</span></p></main>
      <script src="/app/reader.js"></script>`,
  }));
  await open(page, 'inkstyles/s/0.html');
  const out = await page.evaluate(() => {
    const y = (window as any).yy;
    const inkColorCss = '--yy-read-l:#B8600E;--yy-read-d:#F0B65E;--yy-read-bg-l:rgba(184,96,14,0.22);--yy-read-bg-d:rgba(240,182,94,0.30)';

    // 0. Default without data-yy-ink-style is 'text' (vivid cobalt #1F5CC4, zero underline bars).
    y.setActive(0, { durationMs: 2000, playing: false, elapsedMs: 500 });
    const defaultColor = getComputedStyle(document.querySelector('.s[data-s="0"]')!).color;
    const defaultBars = document.querySelectorAll('yy-ink > i').length;
    const defaultReadHl = CSS.highlights.has('yy-read-text');

    // 1. text mode on light paper with custom color: computed color is #B8600E.
    y.applySettings({ inkStyle: 'text', inkColors: inkColorCss });
    const textLightColor = getComputedStyle(document.querySelector('.s[data-s="0"]')!).color;
    const textBars = document.querySelectorAll('yy-ink > i').length;
    const hasReadHl = CSS.highlights.has('yy-read-text');

    // 2. switch paper to dark: computed color adapts to #F0B65E automatically.
    y.applySettings({ paper: 'dark' });
    const textDarkColor = getComputedStyle(document.querySelector('.s[data-s="0"]')!).color;

    // 3. fill mode: rounded boxes behind text in yy-ink.yy-ink-fill, text stays clean paper ink.
    y.applySettings({ paper: 'plain', inkStyle: 'fill' });
    const fillBoxes = document.querySelectorAll('yy-ink.yy-ink-fill > i.yy-ink-box').length;
    const fillReadHl = CSS.highlights.has('yy-read-text');

    // 4. sweep mode: soft base + animated sweep bar.
    y.applySettings({ inkStyle: 'sweep' });
    const sweepBase = document.querySelectorAll('yy-ink.yy-ink-sweep > i.yy-ink-base').length;
    const sweepBars = document.querySelectorAll('yy-ink.yy-ink-sweep > i.yy-ink-bar').length;

    // 5. line mode: classic sweeping underline bars.
    y.applySettings({ inkStyle: 'line' });
    const lineBars = document.querySelectorAll('yy-ink > i').length;

    // 6. focus mode: data-yy-reading="1" dims non-active sentence, keeps active at opacity 1.
    y.applySettings({ inkStyle: 'focus', motion: 'reduced' });
    const activeOpacity = getComputedStyle(document.querySelector('.s[data-s="0"]')!).opacity;
    const otherOpacity = getComputedStyle(document.querySelector('.s[data-s="1"]')!).opacity;
    const readingOn = document.documentElement.getAttribute('data-yy-reading');

    // 7. clearing active removes data-yy-reading and yy-read-text.
    y.setActive(null);
    const readingOff = document.documentElement.getAttribute('data-yy-reading');
    const clearedHl = !CSS.highlights.has('yy-read-text');

    return {
      defaultColor,
      defaultBars,
      defaultReadHl,
      textLightColor,
      textDarkColor,
      textBars,
      hasReadHl,
      fillBoxes,
      fillReadHl,
      sweepBase,
      sweepBars,
      lineBars,
      activeOpacity,
      otherOpacity,
      readingOn,
      readingOff,
      clearedHl,
    };
  });
  expect(out.defaultColor).toBe('rgb(31, 92, 196)');
  expect(out.defaultBars).toBe(0);
  expect(out.defaultReadHl).toBe(true);
  expect(out.textLightColor).toBe('rgb(184, 96, 14)');
  expect(out.textDarkColor).toBe('rgb(240, 182, 94)');
  expect(out.textBars).toBe(0);
  expect(out.hasReadHl).toBe(true);
  expect(out.fillBoxes).toBeGreaterThan(0);
  expect(out.fillReadHl).toBe(false);
  expect(out.sweepBase).toBeGreaterThan(0);
  expect(out.sweepBars).toBeGreaterThan(0);
  expect(out.lineBars).toBeGreaterThan(0);
  expect(out.activeOpacity).toBe('1');
  expect(parseFloat(out.otherOpacity)).toBeLessThan(0.4);
  expect(out.readingOn).toBe('1');
  expect(out.readingOff).toBeNull();
  expect(out.clearedHl).toBe(true);
});

test('color layers highlight multi-sentence quotes, render tint boxes, and respect read-aloud priority', async ({ page }) => {
  await page.route('**/book/colorrules/s/0.html', (route) => route.fulfill({
    contentType: 'text/html',
    body: `<!DOCTYPE html><meta charset="utf-8"><link rel="stylesheet" href="/app/reader.css">
      <main id="yy-content"><p><span class="s" data-s="0">他说：“我买几个橘子去。</span><span class="s" data-s="1">你就在此地，不要走动。”</span></p></main>
      <script src="/app/reader.js"></script>`,
  }));
  await open(page, 'colorrules/s/0.html');
  const out = await page.evaluate(() => {
    const y = (window as any).yy;
    y.setColorLayers([
      {
        id: 'r1',
        lightColor: '#255899',
        darkColor: '#7BAEE8',
        lightBg: 'rgba(37,88,153,0.14)',
        darkBg: 'rgba(123,174,232,0.22)',
        style: 'tint',
        priority: 40,
        spans: [{ start: { s: 0, o: 3 }, end: { s: 1, o: 12 } }],
      },
    ]);
    const hl = CSS.highlights.get('yy-cr-0') as Highlight | undefined;
    const range = hl ? (Array.from(hl)[0] as Range | undefined) : undefined;
    const tintBoxes = document.querySelectorAll('yy-cr-fills > i').length;
    const styleText = document.getElementById('yy-color-rules')?.textContent || '';

    y.applySettings({ inkStyle: 'text' });
    y.setActive(0, { durationMs: 1000, playing: false, elapsedMs: 0 });
    const readHl = CSS.highlights.get('yy-read-text') as Highlight | undefined;
    const readWins = (readHl?.priority ?? 0) > (hl?.priority ?? 0);

    y.setColorLayers(null);
    const cleared = !CSS.highlights.has('yy-cr-0') && document.querySelectorAll('yy-cr-fills > i').length === 0;
    return { matched: range?.toString(), tintBoxes, hasDarkRule: styleText.includes('#7BAEE8'), readWins, cleared };
  });
  expect(out).toEqual({
    matched: '“我买几个橘子去。你就在此地，不要走动。”',
    tintBoxes: expect.any(Number),
    hasDarkRule: true,
    readWins: true,
    cleared: true,
  });
  expect(out.tintBoxes).toBeGreaterThan(0);
});

// Ink-line behavior for sentence-by-sentence playback (Issue #137):
// - Resting at the end of a completed sentence keeps the full ink highlight on sentence N.
// - True pause/resume freezes and resumes mid-sentence.
// - Replaying sentence N rewinds cleanly to 0; advancing moves to N+1.
test('ink line rests fully drawn on sentence N when paused at sentence end, then replays cleanly', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  await page.evaluate(() => (window as any).yy.applySettings({ inkStyle: 'line' }));

  // Start speaking sentence 1.
  await page.evaluate(() => (window as any).yy.setActive(1, { durationMs: 2400, elapsedMs: 0, playing: true }));
  const mid = await page.evaluate(() => {
    (window as any).yy.setActive(1, { durationMs: 2400, elapsedMs: 1100, playing: false });
    return (window as any).yy.ink();
  });
  expect(mid.sentence).toBe(1);
  expect(mid.playing).toBe(false);
  expect(mid.elapsed).toBeCloseTo(1100, 0);

  // Sentence 1 finishes in step mode: highlight stays on sentence 1 with full progress (elapsed == duration).
  const atEnd = await page.evaluate(() => {
    (window as any).yy.setActive(1, { durationMs: 2400, elapsedMs: 2400, playing: false });
    const st = (window as any).yy.ink();
    const bars = Array.from(document.querySelectorAll('yy-ink > i'));
    const fullCount = bars.filter((el) => {
      const m = getComputedStyle(el).transform;
      // scaleX(1) renders as matrix(1, 0, 0, 1, 0, 0) or 'none'
      return m === 'none' || m.startsWith('matrix(1,');
    }).length;
    return { st, barCount: bars.length, fullCount, hasClass: document.querySelector('.s[data-s="1"]')?.classList.contains('yy-ink') };
  });
  expect(atEnd.st.sentence).toBe(1);
  expect(atEnd.st.playing).toBe(false);
  expect(atEnd.st.elapsed).toBe(2400);
  expect(atEnd.hasClass).toBe(true);
  if (atEnd.barCount > 0) {
    expect(atEnd.fullCount).toBe(atEnd.barCount);
  }

  // Replaying sentence 1 restarts from 0 while playing.
  const replayed = await page.evaluate(() => {
    (window as any).yy.setActive(1, { durationMs: 2400, elapsedMs: 0, playing: true });
    return (window as any).yy.ink();
  });
  expect(replayed.sentence).toBe(1);
  expect(replayed.playing).toBe(true);
  expect(replayed.elapsed).toBeLessThan(200);

  // Advancing to sentence 2 switches highlight cleanly to sentence 2.
  const next = await page.evaluate(() => {
    (window as any).yy.setActive(2, { durationMs: 1800, elapsedMs: 0, playing: true });
    return {
      st: (window as any).yy.ink(),
      oldHasClass: document.querySelector('.s[data-s="1"]')?.classList.contains('yy-ink'),
      newHasClass: document.querySelector('.s[data-s="2"]')?.classList.contains('yy-ink'),
    };
  });
  expect(next.st.sentence).toBe(2);
  expect(next.st.playing).toBe(true);
  expect(next.oldHasClass).toBe(false);
  expect(next.newHasClass).toBe(true);
});
