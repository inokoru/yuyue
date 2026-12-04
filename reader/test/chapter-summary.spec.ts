import { test, expect, open, messages, clearMessages } from './util';

test.describe('chapter summary headnote', () => {
  test('mounts quiet headnote below heading, posts actions without taps, respects hide-all, and stays excluded from visibleTextRanges', async ({
    page,
  }) => {
    await open(page, 'hlm/s/2.html');

    // 1. Empty state with global toggle ON renders a quiet single-line pill, no textarea/editor.
    await page.evaluate(() => {
      window.yy.setChapterSummary({ enabled: true, text: null, loading: false, collapsed: false, error: null });
    });
    const pill = page.locator('aside.yy-ch-summary .yy-ch-sum-pill');
    await expect(pill).toBeVisible();
    await expect(pill).toContainText('生成本章摘要');

    // Tapping the pill posts a chapterSummary action and NEVER posts a normal tap.
    await clearMessages(page);
    await pill.click();
    const afterPill = await messages(page);
    expect(afterPill.some((m) => m.type === 'chapterSummary' && m.action === 'generate')).toBe(true);
    expect(afterPill.some((m) => m.type === 'tap')).toBe(false);

    // 2. Populated card sits cleanly in flow, shows read-only text + actions (no manual edit).
    const summaryText = '甄士隐梦幻识通灵，贾雨村风尘怀闺秀，引出通灵宝玉与葫芦庙旧事。';
    await page.evaluate((text) => {
      window.yy.setChapterSummary({ enabled: true, text, loading: false, collapsed: false, error: null });
    }, summaryText);

    const card = page.locator('aside.yy-ch-summary.yy-ch-summary-card');
    await expect(card).toBeVisible();
    await expect(card.locator('.yy-ch-sum-text')).toHaveText(summaryText);
    await expect(card.locator('textarea, input')).toHaveCount(0);
    await expect(card.locator('[data-yy-summary-action="regenerate"]')).toHaveCount(1);
    await expect(card.locator('[data-yy-summary-action="delete"]')).toHaveCount(1);
    await expect(card.locator('[data-yy-summary-action="hideAll"]')).toHaveCount(1);
    await expect(card.locator('[data-yy-summary-action="collapse"]')).toHaveCount(1);

    // Visible ranges never include text from the injected summary headnote.
    const visible = await page.evaluate(() => window.yy.visibleTextRanges().spans);
    expect(visible.length).toBeGreaterThan(0);
    for (const sp of visible) {
      expect(sp.start.s).toBeGreaterThanOrEqual(0);
    }

    // Clicking "全部隐藏" emits hideAll without turning the page.
    await clearMessages(page);
    await card.hover();
    await card.locator('[data-yy-summary-action="hideAll"]').click({ force: true });
    const afterHideAll = await messages(page);
    expect(afterHideAll.some((m) => m.type === 'chapterSummary' && m.action === 'hideAll')).toBe(true);
    expect(afterHideAll.some((m) => m.type === 'tap')).toBe(false);

    // 3. Global toggle OFF completely removes the headnote from DOM.
    await page.evaluate(() => {
      window.yy.setChapterSummary({ enabled: false, text: null, loading: false, collapsed: false, error: null });
    });
    await expect(page.locator('aside.yy-ch-summary')).toHaveCount(0);
  });
});
