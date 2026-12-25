import path from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { test, expect } from '@playwright/test';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const CAPTION_HTML = pathToFileURL(path.resolve(HERE, '..', 'dist', 'caption.html')).href;

const ALL_STYLES = [
  'classic', 'glow', 'depth', 'stagger', 'quote',
  'cinema', 'typewriter', 'marker', 'wave',
  'swiss', 'matrix', 'mist', 'verse',
  'ink', 'prism', 'stage', 'margin',
] as const;

test.describe('Desktop Book-Lyrics renderer (17 styles)', () => {
  test('renders all 17 styles across dark and light optics without console errors', async ({ page }) => {
    const errors: string[] = [];
    page.on('pageerror', (e) => errors.push(e.message));
    page.on('console', (m) => {
      if (m.type() === 'error') errors.push(m.text());
    });

    await page.setViewportSize({ width: 760, height: 420 });
    await page.goto(CAPTION_HTML);

    const exposed = await page.evaluate(() => Boolean(window.yyCaption) && window.yyCaption!.styles.length);
    expect(exposed).toBe(17);

    for (const style of ALL_STYLES) {
      for (const lightBg of [false, true]) {
        await page.evaluate(
          ({ style, lightBg }) => {
            window.yyCaption!.updateState({
              style,
              lightBg,
              playing: true,
              progress: 0.45,
              lit: false,
              altPeek: false,
              config: {
                fontId: 'system',
                fontSize: 26,
                rows: 2,
                subMode: 'auto',
              },
              line: {
                text: style === 'prism'
                  ? 'It is only with the heart that one can see rightly.'
                  : '天下真有这样标致的人物，我今儿才算见了！',
                prevText: '你们听听，这可是咱们家有名的“凤辣子”来了。',
                nextText: '只听后院中有人笑声：“我来迟了，不曾迎接远客！”',
                trans: style === 'prism' ? '只有用心才能看得清。' : '',
                speaker: '王熙凤',
                speakerSide: 'right',
                speakerAvatar: '凤',
                speakerColor: '#8A5A52',
                bookTitle: '红楼梦',
                chapter: '第三回',
                timeLabel: '01:30',
                seqLabel: '01 / 05',
              },
            });
            window.yyCaption!.setProgress(0.62);
          },
          { style, lightBg },
        );

        const measure = await page.evaluate(() => window.yyCaption!.getMeasure());
        expect(measure.width, `style=${style} light=${lightBg}`).toBeGreaterThan(20);
        expect(measure.height, `style=${style} light=${lightBg}`).toBeGreaterThan(20);
      }
    }

    expect(errors).toEqual([]);
  });

  test('prism style clears blurred translation on lit or altPeek', async ({ page }) => {
    await page.setViewportSize({ width: 720, height: 220 });
    await page.goto(CAPTION_HTML);

    await page.evaluate(() => {
      window.yyCaption!.updateState({
        style: 'prism',
        lightBg: false,
        playing: true,
        progress: 0.5,
        lit: false,
        altPeek: false,
        config: { rows: 2, subMode: 'translation' },
        line: {
          text: 'What is essential is invisible to the eye.',
          trans: '真正重要的东西，用眼睛是看不见的。',
        },
      });
    });

    const blurred = await page.locator('[data-role="prism-sub-row"]').evaluate((el) => getComputedStyle(el).filter);
    expect(blurred).toContain('blur');

    await page.evaluate(() => window.yyCaption!.setAltPeek(true));
    const cleared = await page.locator('[data-role="prism-sub-row"]').evaluate((el) => (el as HTMLElement).style.filter);
    expect(cleared).toBe('blur(0px)');

    // Retired v1 frameless clouds must not be rendered; classic custom palette must sanitize CSS injection.
    await page.evaluate(() => {
      window.yyCaption!.updateState({
        style: 'classic',
        lightBg: false,
        playing: true,
        progress: 0.5,
        config: {
          styleParams: {
            palette: 'custom',
            customTop: 'red;background:url(evil)',
            customBot: '#10b981',
          },
        },
        line: { text: '这是一段会换行的较长书词用于验证逐词扫色不会被上下截断。' },
      });
    });
    expect(await page.locator('.shade-cloud-dark, .shade-cloud-light').count()).toBe(0);
    expect(await page.locator('.k-word').count()).toBeGreaterThan(5);
    const html = await page.locator('#caption-host').innerHTML();
    expect(html).not.toContain('url(evil)');
  });

  test('centered desktop-lyrics layout centers horizontal text when cover is hidden', async ({ page }) => {
    await page.setViewportSize({ width: 720, height: 220 });
    await page.goto(CAPTION_HTML);

    await page.evaluate(() => {
      window.yyCaption!.updateState({
        style: 'classic',
        lightBg: true,
        centered: true,
        playing: true,
        progress: 0.5,
        line: { text: '天下真有这样标致的人物，我今儿才算见了！', nextText: '只听后院中有人笑声' },
      });
    });

    const attrs = await page.evaluate(() => {
      const host = document.getElementById('caption-host')!;
      const tc = host.querySelector('.cap-tc') as HTMLElement;
      return {
        hostCentered: host.dataset.centered,
        tcAlign: getComputedStyle(tc).textAlign,
      };
    });
    expect(attrs.hostCentered).toBe('true');
    expect(attrs.tcAlign).toBe('center');

    await page.evaluate(() => {
      window.yyCaption!.updateState({
        style: 'classic',
        lightBg: true,
        centered: false,
        playing: true,
        progress: 0.5,
        line: { text: '有封面时保持左对齐' },
      });
    });
    const leftAlign = await page.evaluate(() => {
      const tc = document.querySelector('#caption-host .cap-tc') as HTMLElement;
      return getComputedStyle(tc).textAlign;
    });
    expect(leftAlign).toBe('left');
  });

  test('overflowing long caption tracks active token vertically with dynamic edge fades and wheel lookback', async ({
    page,
  }) => {
    // Compact floating caption viewport matching a mobile floating card (320×96)
    await page.setViewportSize({ width: 320, height: 96 });
    await page.goto(CAPTION_HTML);

    const longSentence =
      '"Even after everything that happened, I could still tell he was still a good person and that he cared about all of us," she looks to the window, pausing quietly before whispering, "and I never stopped believing he would come home before winter ended."';

    await page.evaluate((text) => {
      window.yyCaption!.updateState({
        style: 'classic',
        lightBg: true,
        playing: true,
        progress: 0.0,
        config: { fontId: 'system', fontSize: 20, rows: 1 },
        line: { text },
      });
    }, longSentence);

    const atStart = await page.evaluate(() => {
      const root = document.getElementById('caption-root')!;
      const host = document.getElementById('caption-host')!;
      const m = new DOMMatrix(getComputedStyle(host).transform);
      return {
        overflow: root.dataset.overflow,
        edge: root.dataset.overflowEdge,
        ty: m.m42,
      };
    });
    expect(atStart.overflow).toBe('true');
    // At line 1, top edge must remain crisp (only bottom fades)
    expect(atStart.edge).toBe('bottom');
    expect(Math.abs(atStart.ty)).toBeLessThan(1);

    // Mid-sentence: active spoken token should be brought into the viewport center band
    await page.evaluate(() => window.yyCaption!.setProgress(0.55));
    await page.waitForTimeout(260);
    const atMid = await page.evaluate(() => {
      const root = document.getElementById('caption-root')!;
      const host = document.getElementById('caption-host')!;
      const rootRect = root.getBoundingClientRect();
      const words = Array.from(host.querySelectorAll<HTMLElement>('.k-word'));
      const active = words.find((el) => {
        const s = parseFloat(el.dataset.s || '0');
        const e = parseFloat(el.dataset.e || '1');
        return 0.55 >= s && 0.55 <= e;
      });
      const r = active!.getBoundingClientRect();
      const midY = r.top + r.height / 2;
      return {
        edge: root.dataset.overflowEdge,
        midY,
        rootH: rootRect.height,
        inView: r.top >= rootRect.top - 2 && r.bottom <= rootRect.bottom + 2,
      };
    });
    expect(atMid.inView).toBe(true);
    expect(Math.abs(atMid.midY - atMid.rootH / 2)).toBeLessThan(26);
    expect(atMid.edge).toBe('both');

    // End of sentence: pinned at bottom, bottom edge must stay crisp (only top fades)
    await page.evaluate(() => window.yyCaption!.setProgress(0.98));
    await page.waitForTimeout(260);
    const atEnd = await page.evaluate(() => {
      const root = document.getElementById('caption-root')!;
      const host = document.getElementById('caption-host')!;
      const words = Array.from(host.querySelectorAll<HTMLElement>('.k-word'));
      const last = words[words.length - 1]!;
      const rootRect = root.getBoundingClientRect();
      const lastRect = last.getBoundingClientRect();
      return {
        edge: root.dataset.overflowEdge,
        lastVisible: lastRect.bottom <= rootRect.bottom + 4 && lastRect.top >= rootRect.top - 2,
      };
    });
    expect(atEnd.edge).toBe('top');
    expect(atEnd.lastVisible).toBe(true);

    // Wheel lookback scrolls back up while paused and stays until resumed
    await page.evaluate(() => window.yyCaption!.setPlaying(false));
    await page.mouse.move(160, 48);
    await page.mouse.wheel(0, -600);
    await page.waitForTimeout(40);
    const afterWheel = await page.evaluate(() => {
      const root = document.getElementById('caption-root')!;
      const host = document.getElementById('caption-host')!;
      return {
        edge: root.dataset.overflowEdge,
        ty: new DOMMatrix(getComputedStyle(host).transform).m42,
      };
    });
    expect(afterWheel.edge).toBe('bottom');
    expect(Math.abs(afterWheel.ty)).toBeLessThan(1);

    // Resuming playback snaps back to active token
    await page.evaluate(() => window.yyCaption!.setPlaying(true));
    await page.waitForTimeout(260);
    const afterResume = await page.evaluate(() => document.getElementById('caption-root')!.dataset.overflowEdge);
    expect(afterResume).toBe('top');

    // Non-overflowing short text clears overflow & edge mask
    await page.evaluate(() => {
      window.yyCaption!.updateState({
        style: 'classic',
        lightBg: true,
        playing: true,
        progress: 0.5,
        config: { fontId: 'system', fontSize: 20, rows: 1 },
        line: { text: '短句测试' },
      });
    });
    const shortState = await page.evaluate(() => {
      const root = document.getElementById('caption-root')!;
      return { overflow: root.dataset.overflow, edge: root.dataset.overflowEdge };
    });
    expect(shortState.overflow).toBe('false');
    expect(shortState.edge).toBe('none');
  });
});
