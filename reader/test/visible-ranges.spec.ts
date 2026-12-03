import { test, expect, open } from './util';

test.describe('visibleTextRanges', () => {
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
});
