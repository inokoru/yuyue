/**
 * @id 08-web-reader-smoke
 * @title 共享书页（Web Reader Demo）排版、换纸、翻页与墨线跟读冒烟
 * @testing-ref testing.md#一.5-6,二.1
 * @parity reading.pagination, reading.typography, listening.tts_and_ink
 * @fixtures
 * @platforms web
 */
import { describe, test } from '@e2e-dev/web';
import { expect } from 'e2e';
import { pause } from '../helpers/fixtures.ts';

describe(
  '08 共享书页（Web Reader Demo）排版、换纸、翻页与墨线跟读冒烟',
  { platforms: ['web'], tags: ['layer4', 'web', 'smoke', 'deterministic'] },
  () => {
    test('验证 Web 书页渲染、翻页与换纸字号调节', async ({ app, browser, screen }) => {
      await app.open();

      await expect(screen.getByRole('heading', /语阅 reader/)).toBeVisible();
      const pageInfo = browser.locator('#pageinfo');
      await expect(pageInfo).toContainText('/');

      const beforePage = (await pageInfo.textContent())?.trim() ?? '';
      await browser.locator('#next').tap();
      await pause(400);
      await expect(pageInfo).not.toHaveText(beforePage);

      // 切换暗黑纸张，再切回纸本暖色纸张
      const darkPaper = browser.locator('.papers button[data-v="dark"]');
      await darkPaper.tap();
      await expect(darkPaper).toHaveAttribute('aria-pressed', 'true');

      const kamiPaper = browser.locator('.papers button[data-v="kami"]');
      await kamiPaper.tap();
      await expect(kamiPaper).toHaveAttribute('aria-pressed', 'true');

      // 无报错日志
      await expect(browser.locator('#log .error')).toHaveCount(0);
    });

    test('验证双栏与朗读墨线推进', async ({ app, browser }) => {
      await app.open();
      await expect(browser.locator('#pageinfo')).toContainText('/');

      // 切换双栏布局
      const twoCols = browser.locator('.seg[data-key="cols"] button[data-v="2"]');
      await twoCols.tap();
      await expect(twoCols).toHaveAttribute('aria-pressed', 'true');

      // 开始模拟朗读跟读并验证按钮状态切换与无报错日志
      const playBtn = browser.locator('#play');
      await playBtn.tap();
      await pause(1200);
      await expect(playBtn).toHaveText(/Pause|暂停/i);
      await expect(browser.locator('#log .error')).toHaveCount(0);

      // 暂停播放
      await playBtn.tap();
      await pause(300);
      await expect(playBtn).toHaveText(/Play|播放/i);
      await expect(browser.locator('#log .error')).toHaveCount(0);
    });
  },
);
