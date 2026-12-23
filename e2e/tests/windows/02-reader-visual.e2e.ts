/**
 * @id win-02-reader-visual
 * @title Windows 正式版验收：深色模式《红楼梦》翻页、目录跳章、排版面板与 PDF 渲染
 * @testing-ref testing.md#一.5-6
 * @parity reading.pagination, reading.typography
 * @fixtures books/hongloumeng.epub, books/sample.pdf
 * @platforms windows
 */
import { pause, winTest as test } from '../../helpers/fixtures.ts';

test.describe(
  'Windows 正式版：阅读器与 PDF 视觉验收',
  { platforms: ['windows'], tags: ['windows-release', 'reader'] },
  () => {
    test.afterEach(async ({ yuyueWin }) => {
      await yuyueWin.close();
    });

    test('深色模式打开红楼梦并验证翻页、目录跳章与排版面板', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ theme: 'dark', fixtures: ['hongloumeng.epub'] });
      await agent.waitFor('语阅窗口已以深色模式打开《红楼梦》并显示正文内容', {
        timeout: 25_000,
        vision: true,
      });
      await agent.assert(
        '界面为深色背景，正文文字对比度清晰可读，左右边界与顶部工具栏没有互相遮挡或撑破',
        { vision: true },
      );

      await yuyueWin.pressKey('ArrowRight');
      await pause(800);
      await agent.assert('翻页后阅读器仍然处于正常显示状态，没有白屏、卡死或错位', {
        vision: true,
      });

      await agent.act(
        '点击语阅窗口顶部标题栏最左侧的侧边栏开关图标（SidebarToggleBtn，位于窗口标题栏而不是阅读工具栏内）展开左侧「目录」面板，然后在目录列表中点击任意一个正文回目标题（如「第一回」或「第二回」）',
      );
      await pause(1000);
      await agent.assert(
        '语阅窗口内左侧目录面板正常显示《红楼梦》章节列表且右侧正文清晰可读，没有界面重叠或报错弹窗',
        { vision: true },
      );

      await agent.act('点击顶部阅读工具栏中的「Aa」（排版）按钮打开排版浮层');
      await pause(800);
      await agent.assert(
        '排版浮层完整可见，包含纸张主题、字号或行距调节控件，深色模式下对比度清晰无裁切',
        { vision: true },
      );

      await yuyueWin.pressKey('Escape');
      await pause(400);
      await yuyueWin.checkLog();
    });

    test('打开 PDF 夹具校验页面渲染', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ fixtures: ['sample.pdf'] });
      await agent.waitFor('语阅窗口已打开 PDF 阅读视图并渲染出文档页面内容', {
        timeout: 25_000,
        vision: true,
      });
      await agent.assert('PDF 页面内容正常可见，没有空白画布、错位或崩溃提示', {
        vision: true,
      });
      await yuyueWin.checkLog();
    });
  },
);
