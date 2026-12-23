/**
 * @id win-01-shelf-smoke
 * @title Windows 正式版验收：空书架首屏状态与《背影》EPUB 中文书页渲染
 * @testing-ref testing.md#一.1-2
 * @parity reading.import.formats
 * @fixtures books/beiying.epub
 * @platforms windows
 */
import { expect, pause, winTest as test } from '../../helpers/fixtures.ts';

test.describe(
  'Windows 正式版：空书架与中文书页冒烟',
  { platforms: ['windows'], tags: ['windows-release', 'smoke'] },
  () => {
    test.afterEach(async ({ yuyueWin }) => {
      await yuyueWin.close();
    });

    test(
      '首次启动空书架状态与核心入口检查（无障碍树确定性校验）',
      { tags: ['deterministic'] },
      async ({ app, screen, yuyueWin }) => {
        await yuyueWin.launch();
        await expect(screen.getByTestId('yy.shelf.import')).toBeVisible({ timeout: 20_000 });
        await expect(screen.getByTestId('yy.shelf.settings')).toBeVisible({ timeout: 10_000 });
        await expect(screen.getByRole('button', /导入/).first()).toBeVisible({ timeout: 10_000 });
        await app.screenshot('win-empty-shelf');
        await yuyueWin.checkLog();
      },
    );

    test('首次启动空书架状态与导入入口视觉检查', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch();
      await agent.waitFor('语阅（Yuyue）桌面应用窗口已出现在屏幕上并完成加载', {
        timeout: 20_000,
        vision: true,
      });
      await agent.assert(
        '窗口中显示的是空书架状态，并且能看到导入书籍的入口按钮或提示，没有崩溃弹窗或遮挡报错框',
        { vision: true },
      );
      await yuyueWin.checkLog();
    });

    test('导入并打开背影 EPUB 校验中文书页渲染', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ fixtures: ['beiying.epub'] });
      await agent.waitFor('语阅阅读界面已打开，并显示《背影》的中文正文内容', {
        timeout: 25_000,
        vision: true,
      });
      await pause(400);
      await agent.assert(
        '中文正文排版清晰可读，没有乱码、没有文字重叠或明显裁切，界面无异常报错框',
        { vision: true },
      );
      await yuyueWin.checkLog();
    });
  },
);
