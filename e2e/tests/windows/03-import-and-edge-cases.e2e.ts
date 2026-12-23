/**
 * @id win-03-import-and-edge-cases
 * @title Windows 正式版验收：GBK TXT 解码、英文原著排版与空文件/坏文件容错
 * @testing-ref testing.md#一.2-4
 * @parity reading.import.formats, reading.import.gbk
 * @fixtures books/beiying-gbk.txt, books/great-gatsby.epub, books/empty.txt, books/broken.epub
 * @platforms windows
 */
import { pause, winTest as test } from '../../helpers/fixtures.ts';

test.describe(
  'Windows 正式版：导入编码与边界容错',
  { platforms: ['windows'], tags: ['windows-release', 'import'] },
  () => {
    test.afterEach(async ({ yuyueWin }) => {
      await yuyueWin.close();
    });

    test('导入 GBK 编码 TXT 验证中文解码不乱码', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ fixtures: ['beiying-gbk.txt'] });
      await agent.waitFor('语阅窗口已打开并显示《背影》相关中文正文内容', {
        timeout: 25_000,
        vision: true,
      });
      await agent.assert(
        '页面上的中文文字清晰正常，没有出现乱码（如问号块或错乱符号），无崩溃弹窗',
        { vision: true },
      );
      await yuyueWin.checkLog();
    });

    test('导入英文原著 EPUB 验证西文排版与翻页', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ fixtures: ['great-gatsby.epub'] });
      await agent.waitFor('语阅阅读界面已打开《The Great Gatsby》英文内容或封面页', {
        timeout: 25_000,
        vision: true,
      });
      await yuyueWin.pressKey('ArrowRight');
      await pause(800);
      await yuyueWin.pressKey('ArrowRight');
      await pause(800);
      await agent.assert(
        '英文排版清晰对齐，字距行距自然，没有文字溢出窗口边界或异常报错框',
        { vision: true },
      );
      await yuyueWin.checkLog();
    });

    test('导入空文件与损坏 EPUB 验证容错不崩溃', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ fixtures: ['empty.txt', 'broken.epub'] });
      await agent.waitFor('语阅桌面应用窗口仍然正常显示在屏幕上', {
        timeout: 20_000,
        vision: true,
      });
      await agent.assert(
        '语阅主窗口保持正常响应状态且无系统崩溃弹窗，明确给出了空文件/损坏文件的错误提示（Toast 或报错信息），并且书架仍为空状态、没有把空文件或损坏文件加入书架',
        { vision: true },
      );
      await yuyueWin.checkLog();
    });
  },
);
