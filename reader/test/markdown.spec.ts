// Markdown reading layout, TOC anchor navigation, UTF-16 emoji+bold highlights,
// code whitespace/copy preservation, and table pagination/scrolling gestures.
// Covers both 320 CSS px narrow screens and 2-column wide layouts (docs/dev/markdown-reading.md §六·2).
import { test, expect, open, clearMessages, messages, checkPaginated } from './util';

test.describe('Markdown acceptance sample (320 CSS px)', () => {
  test.use({ viewport: { width: 320, height: 568 } });

  test('renders semantics, hits emoji + code, highlights across bold+emoji, and preserves code copy', async ({ page }) => {
    await open(page, 'md/s/0.html', { paper: 'plain', paging: 'snap', fs: 17, margin: 16 });

    // No novel first-line indent on headings or code blocks.
    const headingIndent = await page.evaluate(() => getComputedStyle(document.querySelector('h1')!).textIndent);
    expect(parseFloat(headingIndent)).toBe(0);
    const codeIndent = await page.evaluate(() => getComputedStyle(document.querySelector('pre.yy-md-code')!).textIndent);
    expect(parseFloat(codeIndent)).toBe(0);

    // Search hits both emoji prose and code literal.
    const emojiCount = await page.evaluate(() => (window as any).yy.setHits('重点📖', null));
    expect(emojiCount).toBe(1);
    const codeCount = await page.evaluate(() => (window as any).yy.setHits('42', null));
    expect(codeCount).toBe(1);
    await page.evaluate(() => (window as any).yy.setHits(null, null));

    // Cross-bold + emoji selection ("重点📖 记下来") uses exact UTF-16 offsets with zero split emoji.
    const markCheck = await page.evaluate(() => {
      const y = (window as any).yy;
      const frags = Array.from(document.querySelectorAll('.s')) as HTMLElement[];
      // Find the sentence containing "重点📖".
      let targetS = -1;
      for (const f of frags) {
        if ((f.textContent || '').includes('重点📖')) {
          targetS = parseInt(f.getAttribute('data-s') || '-1', 10);
          break;
        }
      }
      const same = frags.filter((f) => parseInt(f.getAttribute('data-s') || '-1', 10) === targetS);
      const full = same.map((f) => f.textContent || '').join('');
      const needle = '重点📖 记下来';
      const startOff = full.indexOf(needle);
      const endOff = startOff + needle.length;
      y.setMarks([
        {
          id: 'm-emoji',
          start: { s: targetS, o: startOff },
          end: { s: targetS, o: endOff },
          style: 'yellow',
          note: true,
        },
      ]);
      const rect = y.markRect('m-emoji');
      // Select programmatically to verify textBetween extracts the exact substring.
      y.select({ s: targetS, o: startOff }, { s: targetS, o: endOff });
      const selText = window.getSelection()?.toString() || '';
      y.clearSelection();
      return { targetS, full, startOff, endOff, rect, selText };
    });

    expect(markCheck.targetS).toBeGreaterThanOrEqual(0);
    expect(markCheck.startOff).toBeGreaterThan(0);
    expect(markCheck.selText).toBe('重点📖 记下来');
    expect(markCheck.rect).not.toBeNull();
    expect(markCheck.rect.width).toBeGreaterThan(10);

    // Font size reflow preserves the highlight box cleanly without errors (navigate to its sentence if pushed to next page).
    await page.evaluate(() => (window as any).yy.applySettings({ fontSize: 22 }));
    await page.evaluate((s) => (window as any).yy.scrollToSentence(s, false), markCheck.targetS);
    const rectAfterReflow = await page.evaluate(() => (window as any).yy.markRect('m-emoji'));
    expect(rectAfterReflow).not.toBeNull();
    expect(rectAfterReflow.width).toBeGreaterThan(10);

    // Code block keeps raw indentation and newlines in DOM for copy.
    const rawCode = await page.evaluate(() => document.querySelector('pre.yy-md-code code')!.textContent);
    expect(rawCode).toBe('  x  =  42\n# 这行属于代码');

    // Internal anchor links & external link attributes remain intact for native tap routing.
    const targets = await page.evaluate(() =>
      Array.from(document.querySelectorAll('a')).map((a) => ({
        text: a.textContent,
        target: a.getAttribute('data-yy-target'),
        external: a.getAttribute('data-yy-external'),
      })),
    );
    expect(targets).toEqual([
      { text: '第一次练习', target: '0#md-h-练习', external: null },
      { text: '第二次练习', target: '0#md-h-练习-1', external: null },
      { text: '参考资料', target: null, external: 'https://example.org/notes' },
    ]);
  });
});

test.describe('Markdown stress: tables, anchors, reflow, gestures (320 CSS px)', () => {
  test.use({ viewport: { width: 320, height: 568 } });

  test('narrow 320px paginated: anchors, exempt indents, wide table pan isolation, long table paging, giant row scroll, code blank lines', async ({ page }) => {
    await open(page, 'md-stress/s/0.html', { paper: 'plain', paging: 'snap', fs: 16, margin: 16, indent: '1' });

    // Even with novel indent=1, quotes, task lists, code and tables have zero text-indent.
    const indents = await page.evaluate(() => ({
      quote: parseFloat(getComputedStyle(document.querySelector('blockquote p')!).textIndent),
      task: parseFloat(getComputedStyle(document.querySelector('li.yy-md-task-item')!).textIndent),
      code: parseFloat(getComputedStyle(document.querySelector('pre.yy-md-code')!).textIndent),
      cell: parseFloat(getComputedStyle(document.querySelector('.yy-md-table-wrap td')!).textIndent),
    }));
    expect(indents).toEqual({ quote: 0, task: 0, code: 0, cell: 0 });

    // Multi-anchor TOC navigation within the same section lands on distinct pages.
    const pWide = await page.evaluate(() => (window as any).yy.scrollToAnchor('md-h-宽表测试', false));
    const pLong = await page.evaluate(() => (window as any).yy.scrollToAnchor('md-h-长表分页', false));
    const pGiant = await page.evaluate(() => (window as any).yy.scrollToAnchor('md-h-超高单元格', false));
    const pCode = await page.evaluate(() => (window as any).yy.scrollToAnchor('md-h-百行代码', false));
    const pEnd = await page.evaluate(() => (window as any).yy.scrollToAnchor('md-h-末节', false));
    // URL-encoded Chinese anchor also resolves identically.
    const pEncoded = await page.evaluate(() => (window as any).yy.scrollToAnchor(encodeURIComponent('md-h-末节'), false));

    expect(pWide).toBeGreaterThanOrEqual(0);
    expect(pLong).toBeGreaterThan(pWide);
    expect(pGiant).toBeGreaterThan(pLong);
    expect(pCode).toBeGreaterThanOrEqual(pGiant);
    expect(pEnd).toBeGreaterThan(pCode);
    expect(pEncoded).toBe(pEnd);

    // Wide 10-column table gets horizontal scroll wrapper (.yy-md-table-x or .yy-md-table-scroll)
    // and rightmost column ("末列R1C10") becomes reachable via table-local horizontal scroll without turning the page.
    await page.evaluate(() => {
      const wrap = document.querySelectorAll('.yy-md-table-wrap')[0] as HTMLElement;
      const firstS = parseInt(wrap.querySelector('.s')!.getAttribute('data-s')!, 10);
      (window as any).yy.scrollToSentence(firstS, false);
    });
    const pageBeforePan = await page.evaluate(() => (window as any).yy.currentPage());
    await clearMessages(page);

    const wideResult = await page.evaluate(() => {
      const wrap = document.querySelectorAll('.yy-md-table-wrap')[0] as HTMLElement;
      const isScrollable = wrap.classList.contains('yy-md-table-x') || wrap.classList.contains('yy-md-table-scroll');
      const maxX = wrap.scrollWidth - wrap.clientWidth;
      // Simulate horizontal wheel gesture over the wide table.
      const rect = wrap.getBoundingClientRect();
      const target = document.elementFromPoint(rect.left + 16, rect.top + 16) || wrap;
      target.dispatchEvent(new WheelEvent('wheel', { deltaX: 120, deltaY: 0, bubbles: true, cancelable: true }));
      const afterWheel = wrap.scrollLeft;
      const canScroll = (window as any).yy.canScrollTableAt(rect.left + 16, rect.top + 16, 1);
      // Scroll all the way right to verify rightmost column is inside the table viewport.
      wrap.scrollLeft = maxX;
      const lastCell = Array.from(wrap.querySelectorAll('td')).find((td) => (td.textContent || '').includes('末列R1C10'))!;
      const wrapRect = wrap.getBoundingClientRect();
      const cellRect = lastCell.getBoundingClientRect();
      return {
        isScrollable,
        maxX,
        afterWheel,
        canScroll,
        rightmostVisible: cellRect.right <= wrapRect.right + 2 && cellRect.left >= wrapRect.left - 2,
      };
    });
    expect(wideResult.isScrollable).toBe(true);
    expect(wideResult.maxX).toBeGreaterThan(100);
    expect(wideResult.afterWheel).toBeGreaterThan(0);
    expect(wideResult.canScroll).toBe(true);
    expect(wideResult.rightmostVisible).toBe(true);
    // Page did NOT accidentally turn while panning the table!
    expect(await page.evaluate(() => (window as any).yy.currentPage())).toBe(pageBeforePan);
    expect(await messages(page, 'tap')).toEqual([]);

    // Returning to normal prose allows normal page turning.
    const turned = await page.evaluate(() => (window as any).yy.nextPage(false));
    expect(turned).toBe(true);
    expect(await page.evaluate(() => (window as any).yy.currentPage())).toBe(pageBeforePan + 1);

    // Long narrow table (35 rows) paginates across multiple pages between rows (not clipped on 1 page!).
    const longTablePages = await page.evaluate(() => {
      const wrap = document.querySelectorAll('.yy-md-table-wrap')[1] as HTMLElement;
      const firstRow = wrap.querySelector('tbody tr:first-child .s')!;
      const lastRow = wrap.querySelector('tbody tr:last-child .s')!;
      const g = (window as any).yy.geometry();
      const sFirst = parseInt(firstRow.getAttribute('data-s')!, 10);
      const sLast = parseInt(lastRow.getAttribute('data-s')!, 10);
      return {
        cls: wrap.className,
        pFirst: g.sentencePages[sFirst],
        pLast: g.sentencePages[sLast],
      };
    });
    expect(longTablePages.cls).toBe('yy-md-table-wrap');
    expect(longTablePages.pLast).toBeGreaterThan(longTablePages.pFirst);

    // Giant single-row table exceeds column height -> switches to .yy-md-table-scroll so tail marker is reachable!
    await page.evaluate(() => (window as any).yy.scrollToAnchor('md-h-超高单元格', false));
    const giantResult = await page.evaluate(() => {
      const wrap = document.querySelectorAll('.yy-md-table-wrap')[2] as HTMLElement;
      const hasScroll = wrap.classList.contains('yy-md-table-scroll');
      const maxY = wrap.scrollHeight - wrap.clientHeight;
      wrap.scrollTop = maxY;
      const tailReached = wrap.scrollTop > 0 && (wrap.textContent || '').includes('GIANT_ROW_TAIL_MARKER');
      return { hasScroll, maxY, tailReached };
    });
    expect(giantResult.hasScroll).toBe(true);
    expect(giantResult.maxY).toBeGreaterThan(50);
    expect(giantResult.tailReached).toBe(true);

    // 100-line code block preserves indentation, blank lines, and reaches final marker across pages.
    const codeCheck = await page.evaluate(() => {
      const code = document.querySelector('pre.yy-md-code code')!.textContent || '';
      const hasIndent = code.includes('    let line_001 = 1;');
      const hasBlankLine = code.includes('\n\n');
      const hasTail = code.includes('CODE_END_MARKER');
      const g = (window as any).yy.geometry();
      const spans = Array.from(document.querySelectorAll('pre.yy-md-code .s'));
      const firstS = parseInt(spans[0].getAttribute('data-s')!, 10);
      const lastS = parseInt(spans[spans.length - 1].getAttribute('data-s')!, 10);
      return { hasIndent, hasBlankLine, hasTail, pFirst: g.sentencePages[firstS], pLast: g.sentencePages[lastS] };
    });
    expect(codeCheck.hasIndent).toBe(true);
    expect(codeCheck.hasBlankLine).toBe(true);
    expect(codeCheck.hasTail).toBe(true);
    expect(codeCheck.pLast).toBeGreaterThan(codeCheck.pFirst);

    // Dark paper & scrolled mode smoke check: dark surfaces stay styled and end marker stays reachable.
    await page.evaluate(() => (window as any).yy.applySettings({ paper: 'dark', mode: 'scrolled' }));
    const darkScrolled = await page.evaluate(() => {
      const preBg = getComputedStyle(document.querySelector('pre.yy-md-code')!).backgroundColor;
      const wideWrap = document.querySelectorAll('.yy-md-table-wrap')[0] as HTMLElement;
      return {
        preBg,
        wideHasX: wideWrap.classList.contains('yy-md-table-x'),
        hasEnd: (document.body.textContent || '').includes('END_OF_DOC'),
      };
    });
    expect(darkScrolled.preBg).not.toBe('rgba(0, 0, 0, 0)');
    expect(darkScrolled.wideHasX).toBe(true);
    expect(darkScrolled.hasEnd).toBe(true);
  });
});

test.describe('Markdown two-column layout (1024x700, cols=2)', () => {
  test.use({ viewport: { width: 1024, height: 700 } });

  test('2-column paginated layout satisfies paginated invariants, anchor jumps, and font-size reflow', async ({ page }) => {
    await open(page, 'md-stress/s/0.html', { paper: 'kami', paging: 'snap', cols: 2, fs: 18, margin: 32 });

    const check = await checkPaginated(page);
    // Filter out intentional wide-table overflow warnings only if none exist; scrollWidth must equal pageCount * W.
    const fatal = check.problems.filter((p) => p.includes('scrollWidth') || p.includes('scrolls vertically'));
    expect(fatal).toEqual([]);
    expect(check.pageCount).toBeGreaterThan(2);

    // Jump to an anchor mid-document, then increase font size and verify the anchor stays on screen.
    const landed = await page.evaluate(() => (window as any).yy.scrollToAnchor('md-h-长表分页', false));
    expect(landed).toBeGreaterThan(0);
    await page.evaluate(() => (window as any).yy.applySettings({ fontSize: 23 }));
    const onScreen = await page.evaluate(() => {
      const el = document.getElementById('md-h-长表分页')!;
      const r = el.getBoundingClientRect();
      return r.left >= -2 && r.right <= window.innerWidth + 2;
    });
    expect(onScreen).toBe(true);
  });
});
