import { test, expect, open, messages, clearMessages } from './util';

test.describe('chapter summary headnote', () => {
  test('mounts inline meta trigger, renders structured & legacy cards, supports collapsed preview & copy, and respects hideChapterMeta/enabled', async ({
    page,
  }) => {
    await open(page, 'hlm/s/2.html');

    const hasMeta = await page.evaluate(() => !!document.querySelector('#yy-content .yy-meta'));

    // 1. Empty state with global toggle ON:
    //    - When `.yy-meta` is present, mounts inline monochrome trigger inside `.yy-meta` with no box below divider.
    //    - Otherwise mounts the fallback quiet whisper pill.
    await page.evaluate(() => {
      window.yy.setChapterSummary({ enabled: true, text: null, loading: false, collapsed: false, error: null });
    });

    if (hasMeta) {
      const metaBtn = page.locator('#yy-content .yy-meta .yy-ch-sum-meta-btn');
      await expect(metaBtn).toBeVisible();
      await expect(metaBtn).toContainText('生成摘要');
      await expect(page.locator('aside.yy-ch-summary')).toHaveCount(0);

      // Clicking the inline meta trigger posts `generate` and NEVER posts a normal tap.
      await clearMessages(page);
      await metaBtn.click();
      const afterMeta = await messages(page);
      expect(afterMeta.some((m) => m.type === 'chapterSummary' && m.action === 'generate')).toBe(true);
      expect(afterMeta.some((m) => m.type === 'tap')).toBe(false);

      // Hiding `.yy-meta` gracefully falls back to the quiet whisper pill below the chapter heading.
      await page.evaluate(() => window.yy.applySettings({ hideChapterMeta: true }));
      const fallbackPill = page.locator('aside.yy-ch-summary .yy-ch-sum-pill');
      await expect(fallbackPill).toBeVisible();
      await expect(fallbackPill).toContainText('生成本章摘要');

      await clearMessages(page);
      await fallbackPill.click();
      const afterFallback = await messages(page);
      expect(afterFallback.some((m) => m.type === 'chapterSummary' && m.action === 'generate')).toBe(true);
      expect(afterFallback.some((m) => m.type === 'tap')).toBe(false);

      // Restoring `.yy-meta` removes the fallback pill and returns to the inline trigger.
      await page.evaluate(() => window.yy.applySettings({ hideChapterMeta: false }));
      await expect(page.locator('#yy-content .yy-meta .yy-ch-sum-meta-btn')).toBeVisible();
      await expect(page.locator('aside.yy-ch-summary')).toHaveCount(0);
    } else {
      const pill = page.locator('aside.yy-ch-summary .yy-ch-sum-pill');
      await expect(pill).toBeVisible();
      await expect(pill).toContainText('生成本章摘要');
      await clearMessages(page);
      await pill.click();
      const afterPill = await messages(page);
      expect(afterPill.some((m) => m.type === 'chapterSummary' && m.action === 'generate')).toBe(true);
      expect(afterPill.some((m) => m.type === 'tap')).toBe(false);
    }

    // 2. Structured summary card renders pure serif title "摘要", lead sentence, and numbered key points.
    const structured =
      '鲁迅回溯弃医从文与成书缘由，道出为新青年助威的初衷。\n\n要点：\n1. 家道中落：奔走质铺与药店看尽世态。\n2. **铁屋子之辩**：应友人邀稿重拾笔杆。';
    await page.evaluate((text) => {
      window.yy.setChapterSummary({ enabled: true, text, loading: false, collapsed: false, error: null });
    }, structured);

    const card = page.locator('aside.yy-ch-summary.yy-ch-summary-card');
    await expect(card).toBeVisible();
    await expect(card.locator('.yy-ch-sum-title')).toHaveText('摘要');
    await expect(card.locator('.yy-ch-sum-icon')).toHaveCount(0);
    await expect(card.locator('.yy-ch-sum-text')).toHaveText('鲁迅回溯弃医从文与成书缘由，道出为新青年助威的初衷。');
    await expect(card.locator('.yy-ch-sum-points-lbl')).toHaveText('要点');
    await expect(card.locator('li.yy-ch-sum-item')).toHaveCount(2);
    await expect(card.locator('li.yy-ch-sum-item').nth(0).locator('strong')).toHaveText('家道中落：');
    await expect(card.locator('li.yy-ch-sum-item').nth(1).locator('strong')).toHaveText('铁屋子之辩：');
    await expect(card.locator('textarea, input, svg, img')).toHaveCount(0);
    await expect(card.locator('[data-yy-summary-copy="1"]')).toHaveCount(1);
    await expect(card.locator('[data-yy-summary-action="regenerate"]')).toHaveCount(1);
    await expect(card.locator('[data-yy-summary-action="delete"]')).toHaveCount(1);
    await expect(card.locator('[data-yy-summary-action="hideAll"]')).toHaveCount(1);
    await expect(card.locator('[data-yy-summary-action="collapse"]')).toHaveCount(1);

    // Local copy updates label to "已复制" without emitting tap or chapterSummary bridge messages.
    await clearMessages(page);
    await card.hover();
    await card.locator('[data-yy-summary-copy="1"]').click({ force: true });
    await expect(card.locator('[data-yy-summary-copy="1"]')).toHaveText('已复制');
    const afterCopy = await messages(page);
    expect(afterCopy.some((m) => m.type === 'tap' || m.type === 'chapterSummary')).toBe(false);

    // 3. Legacy single-paragraph summary renders cleanly without an empty points section.
    const legacyText = '甄士隐梦幻识通灵，贾雨村风尘怀闺秀，引出通灵宝玉与葫芦庙旧事。';
    await page.evaluate((text) => {
      window.yy.setChapterSummary({ enabled: true, text, loading: false, collapsed: false, error: null });
    }, legacyText);
    await expect(card.locator('.yy-ch-sum-text')).toHaveText(legacyText);
    await expect(card.locator('ol.yy-ch-sum-list')).toHaveCount(0);

    // 4. Collapsed state renders the single-line preview bar and posts `expand` on click.
    await page.evaluate((text) => {
      window.yy.setChapterSummary({ enabled: true, text, loading: false, collapsed: true, error: null });
    }, structured);
    const collapsedRow = page.locator('aside.yy-ch-summary.yy-ch-summary-collapsed .yy-ch-sum-collapse-row');
    await expect(collapsedRow).toBeVisible();
    await expect(collapsedRow.locator('.yy-ch-sum-preview')).toContainText('鲁迅回溯弃医从文');
    await clearMessages(page);
    await collapsedRow.click();
    const afterExpand = await messages(page);
    expect(afterExpand.some((m) => m.type === 'chapterSummary' && m.action === 'expand')).toBe(true);
    expect(afterExpand.some((m) => m.type === 'tap')).toBe(false);

    // Visible ranges never include text from the injected summary headnote.
    await page.evaluate((text) => {
      window.yy.setChapterSummary({ enabled: true, text, loading: false, collapsed: false, error: null });
    }, structured);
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

    // 5. Global toggle OFF completely removes both the inline meta trigger and the aside card.
    await page.evaluate(() => {
      window.yy.setChapterSummary({ enabled: false, text: null, loading: false, collapsed: false, error: null });
    });
    await expect(page.locator('aside.yy-ch-summary')).toHaveCount(0);
    await expect(page.locator('[data-yy-summary-meta="1"]')).toHaveCount(0);
  });

  test('explicitly integrates into .yy-meta when present and falls back to quiet bar when hideChapterMeta toggles', async ({
    page,
  }) => {
    const html = `<!doctype html>
<html>
<head>
<meta charset="utf-8">
<link rel="stylesheet" href="/app/reader.css">
</head>
<body>
<main id="yy-content" class="yy-section" data-section="0">
  <h1 class="yy-t yy-t-m"><span class="s" data-s="0">自序</span></h1>
  <div class="yy-meta"><span class="yy-rd">读 9 分钟</span><span>·</span><span class="yy-ls">听 12 分钟</span></div>
  <p><span class="s" data-s="1">我在年青时候也曾经做过许多梦，后来大半忘却了。</span></p>
</main>
<script src="/app/reader.js"></script>
</body>
</html>`;
    await page.route('**/book/summary-meta-test/s/0.html', (route) =>
      route.fulfill({ status: 200, contentType: 'text/html; charset=utf-8', body: html }),
    );
    await open(page, 'summary-meta-test/s/0.html');

    await page.evaluate(() => {
      window.yy.setChapterSummary({ enabled: true, text: null, loading: false, collapsed: false, error: null });
    });

    const metaBtn = page.locator('#yy-content .yy-meta .yy-ch-sum-meta-btn');
    await expect(metaBtn).toBeVisible();
    await expect(metaBtn).toContainText('生成摘要');
    await expect(page.locator('aside.yy-ch-summary')).toHaveCount(0);

    await clearMessages(page);
    await metaBtn.click();
    const afterInline = await messages(page);
    expect(afterInline.some((m) => m.type === 'chapterSummary' && m.action === 'generate')).toBe(true);
    expect(afterInline.some((m) => m.type === 'tap')).toBe(false);

    // Toggle hideChapterMeta -> falls back to whisper pill.
    await page.evaluate(() => window.yy.applySettings({ hideChapterMeta: true }));
    const fallback = page.locator('aside.yy-ch-summary .yy-ch-sum-pill');
    await expect(fallback).toBeVisible();
    await expect(fallback).toContainText('生成本章摘要');

    // Toggle back -> restores inline meta trigger and clears fallback pill.
    await page.evaluate(() => window.yy.applySettings({ hideChapterMeta: false }));
    await expect(metaBtn).toBeVisible();
    await expect(page.locator('aside.yy-ch-summary')).toHaveCount(0);
  });
});
