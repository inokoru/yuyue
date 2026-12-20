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

test('all five read-aloud highlight styles progress with the voice, default to text, and adapt to dark papers', async ({ page }) => {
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
    const readHlText = () =>
      Array.from(CSS.highlights.get('yy-read-text') ?? [])
        .map((r) => (r as Range).toString())
        .join('');
    const scaleXOf = (sel: string) => {
      const el = document.querySelector(sel) as HTMLElement | null;
      if (!el) return -1;
      const tr = getComputedStyle(el).transform;
      if (tr === 'none') return 1;
      const m = tr.match(/matrix\(([^,]+),/);
      return m ? parseFloat(m[1]) : -1;
    };

    // 0. Before voice speaks (elapsedMs = 0, playing = false): nothing ahead of the voice is colored.
    y.setActive(0, { durationMs: 2000, playing: false, elapsedMs: 0 });
    const zeroSpoken = readHlText();

    // 0b. At 25% of sentence (500 / 2000ms): only the first 3 spoken characters ("他说：") are colored;
    // unspoken remainder keeps clean paper ink.
    y.setActive(0, { durationMs: 2000, playing: false, elapsedMs: 500 });
    const quarterSpoken = readHlText();
    const defaultReadFg = getComputedStyle(document.documentElement).getPropertyValue('--yy-read-fg').trim();
    const defaultBars = document.querySelectorAll('yy-ink > i').length;
    const defaultReadHl = CSS.highlights.has('yy-read-text');

    // 0c. At 100% of sentence (2000 / 2000ms): the entire sentence is colored.
    y.setActive(0, { durationMs: 2000, playing: false, elapsedMs: 2000 });
    const fullSpoken = readHlText();

    // 1. text mode on light paper with custom color: --yy-read-fg resolves to #B8600E; reduced motion sets full color.
    y.setActive(0, { durationMs: 2000, playing: false, elapsedMs: 1000 });
    y.applySettings({ inkStyle: 'text', inkColors: inkColorCss });
    const halfSpoken = readHlText();
    const textLightFg = getComputedStyle(document.documentElement).getPropertyValue('--yy-read-fg').trim();
    const textBars = document.querySelectorAll('yy-ink > i').length;
    const hasReadHl = CSS.highlights.has('yy-read-text');

    // 2. switch paper to dark: --yy-read-fg adapts to #F0B65E automatically.
    y.applySettings({ paper: 'dark' });
    const textDarkFg = getComputedStyle(document.documentElement).getPropertyValue('--yy-read-fg').trim();

    // 2b. Default paper-adaptive warm yellow fill when inkColors is cleared (matches official website #FBE7A0 / #EFE3B8).
    y.applySettings({ paper: 'plain', inkStyle: 'fill', inkColors: null });
    const defaultPlainFillBg = getComputedStyle(document.documentElement).getPropertyValue('--yy-read-bg').trim();
    y.applySettings({ paper: 'kami' });
    const defaultKamiFillBg = getComputedStyle(document.documentElement).getPropertyValue('--yy-read-bg').trim();
    y.applySettings({ paper: 'kaminight' });
    const defaultNightFillBg = getComputedStyle(document.documentElement).getPropertyValue('--yy-read-bg').trim();

    // 3. fill mode with custom inkColors: animated bars in yy-ink.yy-ink-fill grow (~0.5 at 1000/2000ms), 3px un-squashed clip.
    y.applySettings({ paper: 'plain', inkStyle: 'fill', inkColors: inkColorCss });
    const fillClips = document.querySelectorAll('yy-ink.yy-ink-fill > u.yy-ink-clip').length;
    const fillBars = document.querySelectorAll('yy-ink.yy-ink-fill i.yy-ink-bar').length;
    const fillPreBoxes = document.querySelectorAll('yy-ink.yy-ink-fill i.yy-ink-box').length;
    const fillMidScale = scaleXOf('yy-ink.yy-ink-fill i.yy-ink-bar');
    const fillReadHl = CSS.highlights.has('yy-read-text');

    // 4. sweep mode: luminous sweep bar grows with audio progress (~0.5 at 1000/2000ms), zero static pre-highlight base.
    y.applySettings({ inkStyle: 'sweep' });
    const sweepBase = document.querySelectorAll('yy-ink.yy-ink-sweep i.yy-ink-base').length;
    const sweepBars = document.querySelectorAll('yy-ink.yy-ink-sweep i.yy-ink-bar').length;
    const sweepMidScale = scaleXOf('yy-ink.yy-ink-sweep i.yy-ink-bar');

    // 5. focus mode (normal motion): dims non-active sentence while active focus bar + text highlight grow with voice (~0.5).
    y.applySettings({ inkStyle: 'focus' });
    const focusBars = document.querySelectorAll('yy-ink.yy-ink-focus i.yy-ink-bar').length;
    const focusMidScale = scaleXOf('yy-ink.yy-ink-focus i.yy-ink-bar');
    const focusHalfSpoken = readHlText();

    // 6. line mode: classic sweeping underline bars (~0.5 at 1000/2000ms).
    y.applySettings({ inkStyle: 'line' });
    const lineBars = document.querySelectorAll('yy-ink > i').length;
    const lineMidScale = scaleXOf('yy-ink > i');

    // 7. focus mode with reduced motion: static full box, dims non-active sentence, keeps active at opacity 1.
    y.applySettings({ inkStyle: 'focus', motion: 'reduced' });
    const activeOpacity = getComputedStyle(document.querySelector('.s[data-s="0"]')!).opacity;
    const otherOpacity = getComputedStyle(document.querySelector('.s[data-s="1"]')!).opacity;
    const readingOn = document.documentElement.getAttribute('data-yy-reading');

    // 8. clearing active removes data-yy-reading and yy-read-text.
    y.setActive(null);
    const readingOff = document.documentElement.getAttribute('data-yy-reading');
    const clearedHl = !CSS.highlights.has('yy-read-text');

    return {
      zeroSpoken,
      quarterSpoken,
      halfSpoken,
      fullSpoken,
      defaultReadFg,
      defaultBars,
      defaultReadHl,
      textLightFg,
      textDarkFg,
      textBars,
      hasReadHl,
      defaultPlainFillBg,
      defaultKamiFillBg,
      defaultNightFillBg,
      fillClips,
      fillBars,
      fillPreBoxes,
      fillMidScale,
      fillReadHl,
      sweepBase,
      sweepBars,
      sweepMidScale,
      focusBars,
      focusMidScale,
      focusHalfSpoken,
      lineBars,
      lineMidScale,
      activeOpacity,
      otherOpacity,
      readingOn,
      readingOff,
      clearedHl,
    };
  });
  expect(out.zeroSpoken).toBe('');
  expect(out.quarterSpoken).toBe('他说：');
  expect(out.halfSpoken).toBe('他说：“我买');
  expect(out.fullSpoken).toBe('他说：“我买几个橘子去。');
  expect(out.defaultReadFg.toUpperCase()).toBe('#1F5CC4');
  expect(out.defaultBars).toBe(0);
  expect(out.defaultReadHl).toBe(true);
  expect(out.textLightFg.toUpperCase()).toBe('#B8600E');
  expect(out.textDarkFg.toUpperCase()).toBe('#F0B65E');
  expect(out.textBars).toBe(0);
  expect(out.hasReadHl).toBe(true);
  expect(out.defaultPlainFillBg).toContain('251, 231, 160');
  expect(out.defaultKamiFillBg).toContain('239, 227, 184');
  expect(out.defaultNightFillBg).toContain('233, 210, 140');
  expect(out.fillClips).toBeGreaterThan(0);
  expect(out.fillBars).toBeGreaterThan(0);
  expect(out.fillPreBoxes).toBe(0);
  expect(out.fillMidScale).toBeGreaterThan(0.35);
  expect(out.fillMidScale).toBeLessThan(0.65);
  expect(out.fillReadHl).toBe(false);
  expect(out.sweepBase).toBe(0);
  expect(out.sweepBars).toBeGreaterThan(0);
  expect(out.sweepMidScale).toBeGreaterThan(0.35);
  expect(out.sweepMidScale).toBeLessThan(0.65);
  expect(out.focusBars).toBeGreaterThan(0);
  expect(out.focusMidScale).toBeGreaterThan(0.35);
  expect(out.focusMidScale).toBeLessThan(0.65);
  expect(out.focusHalfSpoken).toBe('他说：“我买');
  expect(out.lineBars).toBeGreaterThan(0);
  expect(out.lineMidScale).toBeGreaterThan(0.35);
  expect(out.lineMidScale).toBeLessThan(0.65);
  expect(out.activeOpacity).toBe('1');
  expect(parseFloat(out.otherOpacity)).toBeLessThan(0.4);
  expect(out.readingOn).toBe('1');
  expect(out.readingOff).toBeNull();
  expect(out.clearedHl).toBe(true);
});

test('translation-only mode progressively highlights <yy-tr> as each source sentence is spoken', async ({ page }) => {
  await page.route('**/book/tr-ink/s/0.html', (route) => route.fulfill({
    contentType: 'text/html',
    body: `<!DOCTYPE html><meta charset="utf-8"><link rel="stylesheet" href="/app/reader.css">
      <main id="yy-content"><p><span class="s" data-s="0">First sentence. </span><span class="s" data-s="1">Second sentence.</span></p></main>
      <script src="/app/reader.js"></script>`,
  }));
  await open(page, 'tr-ink/s/0.html');
  const out = await page.evaluate(() => {
    const y = (window as any).yy;
    y.setTranslations([{ last: 1, text: '第一句译文。第二句译文。', lang: 'zh-Hans' }], true);
    const readHlText = () =>
      Array.from(CSS.highlights.get('yy-read-text') ?? [])
        .map((r) => (r as Range).toString())
        .join('');

    // Halfway through sentence 0 of 2 -> 25% of the translated paragraph ("第一句").
    y.setActive(0, { durationMs: 1000, elapsedMs: 500, playing: false });
    const s0Mid = readHlText();

    // End of sentence 0 -> 50% of the translated paragraph ("第一句译文。").
    y.setActive(0, { durationMs: 1000, elapsedMs: 1000, playing: false });
    const s0End = readHlText();

    // End of sentence 1 -> 100% of the translated paragraph.
    y.setActive(1, { durationMs: 1000, elapsedMs: 1000, playing: false });
    const s1End = readHlText();

    return { s0Mid, s0End, s1End };
  });
  expect(out.s0Mid).toBe('第一句');
  expect(out.s0End).toBe('第一句译文。');
  expect(out.s1End).toBe('第一句译文。第二句译文。');
});

test('bubble mode keeps progressive read-aloud highlight visible inside dialogue bubbles', async ({ page }) => {
  await page.route('**/book/bubble-ink/s/0.html', (route) => route.fulfill({
    contentType: 'text/html',
    body: `<!DOCTYPE html><meta charset="utf-8"><link rel="stylesheet" href="/app/reader.css">
      <main id="yy-content"><p><span class="s" data-s="0">宝玉笑道：“妹妹今日气色好。”</span></p></main>
      <script src="/app/reader.js"></script>`,
  }));
  await open(page, 'bubble-ink/s/0.html');
  const out = await page.evaluate(() => {
    const y = (window as any).yy;
    y.setBubbles([
      { first: 0, last: 0, start: 4, end: 15, who: '宝玉', avatar: '宝', color: '#3B6CB7', right: false },
    ]);
    y.applySettings({ inkStyle: 'fill' });
    y.setActive(0, { durationMs: 2000, elapsedMs: 1000, playing: false });
    const bu = document.querySelector('#yy-content .yy-bq-bu') as HTMLElement | null;
    const buBg = bu ? getComputedStyle(bu).backgroundColor : '';
    const fillBars = document.querySelectorAll('yy-ink.yy-ink-fill i.yy-ink-bar').length;
    return { hasBubble: !!bu, buBg, fillBars };
  });
  expect(out.hasBubble).toBe(true);
  // Translucent rgba(...) so z-index:-1 <yy-ink> bars shine through behind crisp bubble text.
  expect(out.buBg.startsWith('rgba(') || out.buBg.includes('/')).toBe(true);
  expect(out.fillBars).toBeGreaterThan(0);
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

test('color layers and CSS highlights survive continuous-scroll neighbor mounting and mode teardown', async ({ page }) => {
  await page.route('**/book/colorscroll/s/0.html', (route) => route.fulfill({
    contentType: 'text/html',
    body: `<!DOCTYPE html><html lang="zh-CN" data-yy-mode="scrolled"><meta charset="utf-8"><link rel="stylesheet" href="/app/reader.css">
      <main id="yy-content"><p><span class="s" data-s="0">他说：“我买几个橘子去。” hello world</span></p></main>
      <script src="/app/reader.js"></script></html>`,
  }));
  await page.route('**/book/colorscroll/s/1.html*', (route) => route.fulfill({
    contentType: 'text/html',
    body: `<!DOCTYPE html><html lang="zh-CN" data-yy-mode="scrolled"><meta charset="utf-8"><link rel="stylesheet" href="/app/reader.css">
      <main id="yy-content"><p><span class="s" data-s="0">下一章正文。</span></p></main>
      <script src="/app/reader.js"></script></html>`,
  }));
  await open(page, 'colorscroll/s/0.html');
  const out = await page.evaluate(() => {
    const y = (window as any).yy;
    const readRange = (name: string): { collapsed: boolean; text: string } => {
      const hl = CSS.highlights.get(name) as Highlight | undefined;
      const r = hl ? (Array.from(hl)[0] as Range | undefined) : undefined;
      return { collapsed: !r || r.collapsed, text: r ? r.toString() : '' };
    };

    y.setColorLayers([
      {
        id: 'r1',
        lightColor: '#B8600E',
        darkColor: '#F0B65E',
        lightBg: 'rgba(184,96,14,0.22)',
        darkBg: 'rgba(240,182,94,0.30)',
        style: 'tint',
        priority: 40,
        spans: [{ start: { s: 0, o: 3 }, end: { s: 0, o: 13 } }],
      },
    ]);
    y.setMarks([{ id: 'm1', start: { s: 0, o: 0 }, end: { s: 0, o: 2 }, style: 'yellow', note: true }]);
    y.setHits('橘子', { s: 0, nth: 0 });
    y.setVocab(['hello']);
    y.setLooking({ s: 0, o: 20 }, { s: 0, o: 25 });
    y.setSource(0);

    // Mount continuous-scroll neighbor strip, which reparents #yy-content into #yy-continuous-chapter.
    y.setContinuousNeighbors(null, ['1.html?yy-preview=1']);
    const afterMount = {
      wrapped: document.getElementById('yy-content')?.parentElement?.id === 'yy-continuous-chapter',
      color: readRange('yy-cr-0'),
      note: readRange('yy-note'),
      hitNow: readRange('yy-hit-now'),
      vocab: readRange('yy-vocab'),
      look: readRange('yy-look'),
      source: readRange('yy-source'),
      tintBoxes: document.querySelectorAll('yy-cr-fills > i').length,
      styleText: document.getElementById('yy-color-rules')?.textContent || '',
    };

    // Switch back to paginated mode, which unwraps #yy-content out of #yy-continuous-chapter.
    y.applySettings({ mode: 'paginated' });
    const afterTeardown = {
      unwrapped: document.getElementById('yy-continuous-chapter') === null,
      color: readRange('yy-cr-0'),
      note: readRange('yy-note'),
      hitNow: readRange('yy-hit-now'),
      vocab: readRange('yy-vocab'),
      look: readRange('yy-look'),
      source: readRange('yy-source'),
      tintBoxes: document.querySelectorAll('yy-cr-fills > i').length,
    };
    return { afterMount, afterTeardown };
  });

  expect(out.afterMount.wrapped).toBe(true);
  expect(out.afterMount.color).toEqual({ collapsed: false, text: '“我买几个橘子去。”' });
  expect(out.afterMount.note).toEqual({ collapsed: false, text: '他说' });
  expect(out.afterMount.hitNow).toEqual({ collapsed: false, text: '橘子' });
  expect(out.afterMount.vocab).toEqual({ collapsed: false, text: 'hello' });
  expect(out.afterMount.look).toEqual({ collapsed: false, text: 'world' });
  expect(out.afterMount.source).toEqual({ collapsed: false, text: '他说：“我买几个橘子去。” hello world' });
  expect(out.afterMount.tintBoxes).toBeGreaterThan(0);
  expect(out.afterMount.styleText).toContain('#B8600E');
  expect(out.afterMount.styleText).toContain('#F0B65E');

  expect(out.afterTeardown.unwrapped).toBe(true);
  expect(out.afterTeardown.color).toEqual({ collapsed: false, text: '“我买几个橘子去。”' });
  expect(out.afterTeardown.note).toEqual({ collapsed: false, text: '他说' });
  expect(out.afterTeardown.hitNow).toEqual({ collapsed: false, text: '橘子' });
  expect(out.afterTeardown.vocab).toEqual({ collapsed: false, text: 'hello' });
  expect(out.afterTeardown.look).toEqual({ collapsed: false, text: 'world' });
  expect(out.afterTeardown.source).toEqual({ collapsed: false, text: '他说：“我买几个橘子去。” hello world' });
  expect(out.afterTeardown.tintBoxes).toBeGreaterThan(0);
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

test('pending highlight follows each active inkStyle instead of flashing a gray fill box', async ({ page }) => {
  await open(page, 'beiying/s/0.html');

  const checkPending = async (inkStyle: string | null) =>
    page.evaluate((style) => {
      (window as any).yy.applySettings({ inkStyle: style, inkColors: null });
      (window as any).yy.setActive(1, { durationMs: 0, elapsedMs: 0, playing: false });
      const el = document.querySelector('.s[data-s="1"]') as HTMLElement;
      const other = document.querySelector('.s[data-s="2"]') as HTMLElement;
      const cs = getComputedStyle(el);
      const otherCs = getComputedStyle(other);
      return {
        pending: el.classList.contains('yy-ink-pending'),
        bg: cs.backgroundColor,
        bgImg: cs.backgroundImage,
        bgSize: cs.backgroundSize,
        color: cs.color,
        otherColor: otherCs.color,
        opacity: parseFloat(cs.opacity),
        otherOpacity: parseFloat(otherCs.opacity),
      };
    }, inkStyle);

  // line: transparent background (no gray box), faint underline track across full sentence width.
  const line = await checkPending('line');
  expect(line.pending).toBe(true);
  expect(line.bg).toBe('rgba(0, 0, 0, 0)');
  expect(line.bgImg).toContain('linear-gradient');
  expect(line.bgSize).toMatch(/^100%\s+/);

  // text: transparent background, subtle color tint shifted toward --yy-read-fg.
  const text = await checkPending(null);
  expect(text.pending).toBe(true);
  expect(text.bg).toBe('rgba(0, 0, 0, 0)');
  expect(text.color).not.toBe(text.otherColor);

  // fill & sweep: soft translucent background in the highlight palette (not transparent).
  const fill = await checkPending('fill');
  expect(fill.pending).toBe(true);
  expect(fill.bg).not.toBe('rgba(0, 0, 0, 0)');

  const sweep = await checkPending('sweep');
  expect(sweep.pending).toBe(true);
  expect(sweep.bg).not.toBe('rgba(0, 0, 0, 0)');

  // focus: transparent background, active sentence bright while surrounding sentences dim (after 180ms opacity transition).
  const focus = await checkPending('focus');
  expect(focus.pending).toBe(true);
  expect(focus.bg).toBe('rgba(0, 0, 0, 0)');
  expect(focus.opacity).toBeCloseTo(1, 2);
  await expect.poll(() =>
    page.evaluate(() => parseFloat(getComputedStyle(document.querySelector('.s[data-s="2"]') as HTMLElement).opacity)),
  ).toBeLessThan(0.5);
});

test('e-ink read-aloud highlight never paints a solid black box over text across all styles', async ({ page }) => {
  await open(page, 'beiying/s/0.html');

  const inspect = async (inkStyle: string | null) =>
    page.evaluate((style) => {
      (window as any).yy.applySettings({ eink: 1, inkStyle: style, inkColors: null });
      (window as any).yy.setActive(1, { durationMs: 2400, elapsedMs: 600, playing: true });
      const el = document.querySelector('.s[data-s="1"]') as HTMLElement;
      const other = document.querySelector('.s[data-s="2"]') as HTMLElement;
      const cs = getComputedStyle(el);
      const box = document.querySelector('yy-ink > i') as HTMLElement | null;
      return {
        full: el.classList.contains('yy-ink-full'),
        bgImg: cs.backgroundImage,
        bgSize: cs.backgroundSize,
        bgRepeat: cs.backgroundRepeat,
        bgColor: cs.backgroundColor,
        color: cs.color,
        deco: cs.textDecorationLine,
        boxBg: box ? getComputedStyle(box).backgroundColor : null,
        otherOpacity: parseFloat(getComputedStyle(other).opacity),
      };
    }, inkStyle);

  // Default (unset) and explicit text mode: crisp black underline only, NO background-image fill over text.
  for (const style of [null, 'text'] as const) {
    const res = await inspect(style);
    expect(res.full).toBe(true);
    expect(res.bgImg).toBe('none');
    expect(res.bgColor).toBe('rgba(0, 0, 0, 0)');
    expect(res.color).toBe('rgb(0, 0, 0)');
    expect(res.deco).toContain('underline');
  }

  // line mode: thin monochrome bottom underline gradient (no-repeat, sized to line thickness, not full box).
  const line = await inspect('line');
  expect(line.full).toBe(true);
  expect(line.bgImg).toContain('linear-gradient');
  expect(line.bgRepeat).toBe('no-repeat');
  expect(line.bgSize).toMatch(/^100%\s+\d+(\.\d+)?px$/);

  // fill / sweep / focus: translucent 12% gray box behind text (never opaque black).
  for (const style of ['fill', 'sweep', 'focus'] as const) {
    const res = await inspect(style);
    expect(res.bgImg).toBe('none');
    expect(res.boxBg).toBe('rgba(0, 0, 0, 0.12)');
    if (style === 'focus') expect(res.otherOpacity).toBeCloseTo(0.42, 2);
  }
});
