/**
 * @id 05-foreign-lookup-and-vocab
 * @title 外文原著点词查释义、整句翻译与加入生词本
 * @testing-ref testing.md#一.9
 * @parity foreign.lookup_and_vocab
 * @fixtures books/great-gatsby.epub
 * @platforms windows, macos, android, ios
 */
import { describe, test } from 'e2e';
import { ALL_NATIVE_PLATFORMS, pause } from '../helpers/fixtures.ts';

describe(
  '05 外文原著点词查释义、整句翻译与加入生词本',
  { platforms: ALL_NATIVE_PLATFORMS, tags: ['layer4', 'foreign', 'vocab'] },
  () => {
    test('点词查询释义并收藏到生词本', async ({ app, agent }) => {
      await app.open();
      await agent.act('从书架导入并打开测试夹具中的 great-gatsby.epub，进入正文第一章');
      await pause(1500);

      await agent.act('确保外文点词功能已开启，然后单击正文中的一个英文单词');
      await pause(1000);
      await agent.assert('弹出释义卡片，显示该英文单词及中文释义', { vision: true });

      await agent.act('点击卡片上的加入生词本按钮');
      await pause(800);
      await agent.assert('按钮状态变为已加入生词本或已收藏', { vision: true });

      await agent.act('关闭释义卡片并进入生词本视图');
      await pause(1000);
      await agent.assert('生词本列表中包含刚刚收藏的英文单词', { vision: true });
    });
  },
);
