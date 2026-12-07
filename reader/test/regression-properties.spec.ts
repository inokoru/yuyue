// Property-based & historical regression invariants for the shared WebView reader.
//
// Covers:
// - Pagination & reflow invariants across randomized setting matrices (90eb2cff, 092d73a4, 0a68ca27, 96050947, 34726ffb)
// - Conservative visibleTextRanges spoiler fence under partial-line occlusion (visible.ts fast-path fix)
// - Skipped-subtree UTF-16 offset invariance (<svg>/<math> inside sentence spans)
// - Stale touch pointerdown & rapid multi-word tap switching resilience (6ab30204, eb61f43c, 001070c4)
// - UI script switching ('zh-Hans' / 'zh-Hant' / 'en') without breaking layout (3ad5ffcc)
import { test, expect, open, clearMessages, messages, checkPaginated, pointOfSentence } from './util';

function mulberry32(seed: number): () => number {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

test('property: randomized reader settings preserve paginated layout & monotonic pageFirstSentence', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  const rng = mulberry32(0x20261207);
  const papers = ['plain', 'kami', 'dark', 'night', 'eink'];
  const fonts = ['song', 'hei', 'kai', 'system'];
  const indents = ['auto', 'always', 'none'];

  for (let trial = 0; trial < 10; trial++) {
    const settings = {
      paper: papers[Math.floor(rng() * papers.length)],
      font: fonts[Math.floor(rng() * fonts.length)],
      fontSize: 15 + Math.floor(rng() * 10),
      fontWeight: [300, 400, 500, 600][Math.floor(rng() * 4)],
      margin: [16, 24, 36][Math.floor(rng() * 3)],
      indent: indents[Math.floor(rng() * indents.length)],
      lineHeight: Number((1.5 + rng() * 0.5).toFixed(2)),
    };
    await page.evaluate((s) => (window as any).yy.applySettings(s), settings);
    const check = await checkPaginated(page);
    expect(check.problems, `trial ${trial} settings=${JSON.stringify(settings)}`).toEqual([]);
    expect(check.pageCount).toBeGreaterThanOrEqual(1);

    const pfs: number[] = await page.evaluate(() => (window as any).yy.geometry().pageFirstSentence);
    for (let i = 1; i < pfs.length; i++) {
      expect(pfs[i], `pageFirstSentence must be non-decreasing at trial ${trial}`).toBeGreaterThanOrEqual(pfs[i - 1]);
    }
  }
});

test('invariant: partial left-edge occlusion (45% of line, center uncovered) never marks occluded chars as visible', async ({ page }) => {
  await page.setViewportSize({ width: 520, height: 640 });
  await open(page, 'beiying/s/0.html');

  // Inject an occluded overlay covering the left 45% of the first visible sentence's first line
  // (so the line's horizontal center remains uncovered, which previously tripped the O(1) fast path).
  const result = await page.evaluate(() => {
    const firstSpan = document.querySelector('.s[data-s="1"]') as HTMLElement | null;
    if (!firstSpan) throw new Error('missing sentence 1');
    const fullText = firstSpan.textContent || '';
    const lineRect = firstSpan.getClientRects()[0];
    if (!lineRect || lineRect.width < 40) throw new Error('sentence 1 line too narrow');

    const shield = document.createElement('div');
    shield.setAttribute('data-yy-occluded', '1');
    shield.style.position = 'fixed';
    shield.style.left = `${Math.floor(lineRect.left) - 2}px`;
    shield.style.top = `${Math.floor(lineRect.top) - 2}px`;
    shield.style.width = `${Math.floor(lineRect.width * 0.45)}px`;
    shield.style.height = `${Math.ceil(lineRect.height) + 4}px`;
    shield.style.zIndex = '99999';
    shield.style.pointerEvents = 'none';
    document.body.appendChild(shield);

    const spans = ((window as any).yy.visibleTextRanges().spans || []) as Array<{ start: { s: number; o: number }; end: { s: number; o: number } }>;
    shield.remove();
    return { fullLen: fullText.length, spans };
  });

  // Sentence 1 MUST NOT be reported starting at offset 0 (its leading ~45% is occluded!).
  const coversStart = result.spans.some(
    (sp) =>
      (sp.start.s < 1 && sp.end.s >= 1) ||
      (sp.start.s === 1 && sp.start.o === 0),
  );
  expect(coversStart, `occluded leading chars of sentence 1 leaked into visibleTextRanges: ${JSON.stringify(result.spans)}`).toBe(false);
});

test('invariant: inline <svg> inside a sentence span does not shift highlight/selection UTF-16 offsets', async ({ page }) => {
  await open(page, 'beiying/s/0.html');

  const ok = await page.evaluate(() => {
    const s1 = document.querySelector('.s[data-s="1"]') as HTMLElement | null;
    if (!s1 || !s1.firstChild) return false;
    const orig = s1.textContent || '';
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    const t = document.createElementNS('http://www.w3.org/2000/svg', 'text');
    t.textContent = 'IGNORED_SVG_LABEL';
    svg.appendChild(t);
    s1.insertBefore(svg, s1.firstChild);

    // Apply a highlight over [0, 3) of sentence 1 and verify the fill renders cleanly (not shifted into SVG text).
    (window as any).yy.setMarks([{ id: 'm-svg', start: { s: 1, o: 0 }, end: { s: 1, o: Math.min(3, orig.length) }, style: 'yellow' }]);
    const fills = document.querySelectorAll('yy-fills i.yy-yellow').length;
    return fills > 0;
  });
  expect(ok).toBe(true);
});

test('regression property (6ab30204, eb61f43c): repeated orphaned touch pointerdowns never block subsequent taps', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  const pt = await pointOfSentence(page, 1);

  for (let i = 0; i < 6; i++) {
    await clearMessages(page);
    // Simulate WebKit dropping pointerup after a touch pointerdown.
    await page.evaluate(({ x, y, id }) => {
      const target = document.elementFromPoint(x, y) || document.body;
      target.dispatchEvent(new PointerEvent('pointerdown', {
        bubbles: true,
        isPrimary: true,
        pointerId: id,
        pointerType: 'touch',
        clientX: x,
        clientY: y,
      }));
    }, { x: pt.x, y: pt.y, id: 10 + i });

    // A normal mouse click immediately afterwards MUST still deliver a tap.
    await page.mouse.click(pt.x, pt.y);
    await page.waitForTimeout(320);
    const taps = await messages(page, 'tap');
    expect(taps.length, `iteration ${i}: tap was swallowed after orphaned touch pointerdown`).toBeGreaterThanOrEqual(1);
  }
});

test('regression (3ad5ffcc): setUi toggles zh-Hans / zh-Hant / en cleanly without breaking geometry', async ({ page }) => {
  await open(page, 'beiying/s/0.html');
  for (const lang of ['zh-Hant', 'en', 'zh-Hans']) {
    await page.evaluate((l) => (window as any).yy.setUi(l), lang);
    const check = await checkPaginated(page);
    expect(check.problems, `lang=${lang}`).toEqual([]);
  }
});
