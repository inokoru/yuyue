/**
 * @id 01-empty-shelf-and-import
 * @title 空书架状态、多格式导入与 GBK / 坏文件兜底
 * @testing-ref testing.md#一.1-4
 * @parity reading.import.formats, reading.import.gbk
 * @fixtures books/beiying-gbk.txt, books/beiying.epub, books/empty.txt, books/broken.epub
 * @platforms windows, macos, android, ios
 */
import { describe, test } from 'e2e';
import { ALL_NATIVE_PLATFORMS, pause } from '../helpers/fixtures.ts';

describe(
  '01 空书架状态、多格式导入与 GBK / 坏文件兜底',
  { platforms: ALL_NATIVE_PLATFORMS, tags: ['layer4', 'shelf', 'import'], serial: true },
  () => {
    test('检查空书架入口并导入 GBK 文本与 EPUB（去重）', async ({ app, agent }) => {
      await app.open();
      await agent.assert('当前处于语阅书架主界面，可见导入入口且没有意外弹窗阻塞', {
        vision: true,
      });

      await agent.act('点击导入按钮，选择测试夹具中的 beiying-gbk.txt 完成导入');
      await pause(1200);
      await agent.assert('书架上出现《背影》相关条目，书名与中文内容无乱码', { vision: true });

      await agent.act('再次点击导入，选择测试夹具中的 beiying.epub 完成导入');
      await pause(1200);
      await agent.act('再次导入同一个 beiying.epub 文件');
      await pause(1000);
      await agent.assert('书架上不会重复出现两本相同的 beiying.epub', { vision: true });
    });

    test('坏文件与空文件不崩溃且提示明确', async ({ agent }) => {
      await agent.act('点击导入，尝试导入测试夹具中的 empty.txt');
      await pause(1000);
      await agent.assert('界面出现空文件提示，应用未崩溃且未将该空文件加入书架', { vision: true });

      await agent.act('点击导入，尝试导入测试夹具中的 broken.epub');
      await pause(1000);
      await agent.assert('界面出现无法打开或损坏提示，应用未崩溃', { vision: true });
    });
  },
);
