/**
 * @id 08-web-reader-smoke
 * @title 共享书页（Web Reader Demo）排版、换纸、字号、双栏与朗读高亮冒烟
 * @testing-ref testing.md#一.5-6,二.1
 * @parity reading.pagination, reading.typography, listening.tts_and_ink
 * @fixtures
 * @platforms web
 */
import { describe, test } from '@e2e-dev/web';
import { expect } from 'e2e';

describe(
  '08 共享书页（Web Reader Demo）排版、换纸、字号、双栏与朗读高亮冒烟',
  { platforms: ['web'], tags: ['layer4', 'web', 'smoke', 'deterministic'] },
  () => {
    test('验证 Web 书页真实 iframe 渲染、翻页、换纸与字号调节', async ({ app, browser, screen }) => {
      await app.open();

      await expect(screen.getByRole('heading', /语阅 reader/)).toBeVisible();
      const pageInfo = browser.locator('#pageinfo');
      await expect(pageInfo).toContainText('/');

      const frame = browser.frameLocator('#frame');
      const frameHtml = frame.locator('html');
      await expect(frame.locator('.s').first()).toBeVisible();

      // 翻页并确认页码实际前进
      const beforePage = (await pageInfo.textContent())?.trim() ?? '';
      await browser.locator('#next').tap();
      await expect(pageInfo).not.toHaveText(beforePage);

      // 切换暗黑纸张，验证 iframe 内部 html[data-yy-paper="dark"] 生效
      const darkPaper = browser.locator('.papers button[data-v="dark"]');
      await darkPaper.tap();
      await expect(darkPaper).toHaveAttribute('aria-pressed', 'true');
      await expect(frameHtml).toHaveAttribute('data-yy-paper', 'dark');

      // 切回纸本暖色纸张，验证 iframe 内部 html[data-yy-paper="kami"] 生效
      const kamiPaper = browser.locator('.papers button[data-v="kami"]');
      await kamiPaper.tap();
      await expect(kamiPaper).toHaveAttribute('aria-pressed', 'true');
      await expect(frameHtml).toHaveAttribute('data-yy-paper', 'kami');

      // 调节字号，验证输出读数与 iframe 内 --yy-fs 同步变化
      const fontSize = browser.locator('#fontSize');
      await fontSize.fill('24');
      await expect(browser.locator('#fontSizeOut')).toContainText('24');
      await expect(frameHtml).toHaveAttribute('style', /--yy-fs:\s*24px/);

      // 无报错日志
      await expect(browser.locator('#log .error')).toHaveCount(0);
    });

    test('验证桌面预设双栏与 iframe 内朗读高亮激活推进', async ({ app, browser }) => {
      await app.open();
      await expect(browser.locator('#pageinfo')).toContainText('/');

      const frame = browser.frameLocator('#frame');
      const frameHtml = frame.locator('html');
      await expect(frame.locator('.s').first()).toBeVisible();

      // 切换到 Mac 宽视口预设并开启双栏，验证 iframe 内部 --yy-cols: 2
      const macPreset = browser.locator('.seg[data-key="preset"] button[data-v="mac"]');
      await macPreset.tap();
      await expect(macPreset).toHaveAttribute('aria-pressed', 'true');

      const twoCols = browser.locator('.seg[data-key="cols"] button[data-v="2"]');
      await twoCols.tap();
      await expect(twoCols).toHaveAttribute('aria-pressed', 'true');
      await expect(frameHtml).toHaveAttribute('style', /--yy-cols:\s*2\b/);

      // 开始模拟朗读跟读，验证 iframe 内真正进入朗读态并点亮 .yy-ink 句子
      const playBtn = browser.locator('#play');
      await playBtn.tap();
      await expect(playBtn).toHaveText(/Pause|暂停/i);
      await expect(frameHtml).toHaveAttribute('data-yy-reading', '1');
      await expect(frame.locator('.yy-ink').first()).toBeVisible();
      await expect(browser.locator('#log .error')).toHaveCount(0);

      // 暂停播放
      await playBtn.tap();
      await expect(playBtn).toHaveText(/Play|播放/i);
      await expect(browser.locator('#log .error')).toHaveCount(0);
    });
  },
);
