/**
 * @id 03-highlight-thought-and-export
 * @title 选字划线、编辑与复制想法、Markdown 导出
 * @testing-ref testing.md#一.7-8
 * @parity notes.highlights_and_thoughts, notes.export
 * @fixtures books/beiying.epub
 * @platforms windows, macos, android, ios
 */
import { describe, test } from 'e2e';
import { ALL_NATIVE_PLATFORMS, pause } from '../helpers/fixtures.ts';

describe(
  '03 选字划线、编辑与复制想法、Markdown 导出',
  { platforms: ALL_NATIVE_PLATFORMS, tags: ['layer4', 'notes', 'export'], serial: true },
  () => {
    test('选段划线并添加想法', async ({ app, agent }) => {
      await app.open();
      await agent.act('打开《背影》阅读页（若未导入则先导入测试夹具中的 beiying.epub），选中正文中的一句话');
      await pause(800);
      await agent.act('在弹出的选中菜单中点击黄色划线，再点击「写想法」输入「E2E 验收想法」并保存');
      await pause(1000);
      await agent.assert('正文中刚才选中的句子带有高亮划线标记', { vision: true });
    });

    test('从阅读器的笔记列表编辑同一条划线、复制想法并换样式', async ({ agent }) => {
      await agent.act('在阅读器内打开本书的笔记列表，找到「E2E 验收想法」那条划线');
      await pause(800);
      await agent.act(
        '点「编辑想法」（Android 为「改想法」），确认输入框已经填入原有内容，在末尾追加两段各 100 字左右的文本，第二段以「长想法末尾」结束并保存',
      );
      await agent.assert('笔记列表里同一条原文下有修改后的长想法，且没有新增一条划线', { vision: true });

      await agent.act(
        '从这条笔记的操作菜单（Windows 和 Android 点「更多」、macOS 右击、iOS 长按）点「复制想法」。再点「编辑想法」（Android 为「改想法」），全选输入框并粘贴',
      );
      await agent.assert('粘贴的内容有完整的两段追加文本，以「长想法末尾」结束，且没有带入划线原文', {
        vision: true,
      });

      await agent.act('在编辑器输入「这次取消」并取消');
      await agent.assert('笔记仍保留已保存的长想法，且没有显示「这次取消」', { vision: true });

      await agent.act('打开这条笔记的操作菜单，在「更改样式」里选择「蓝色」');
      await agent.act('点这条笔记的原文回到正文');
      await agent.assert('正文中原来的划线显示为蓝色，所选文字范围相同', { vision: true });

      await agent.act('重新打开本书笔记，点同一条的「编辑想法」（Android 为「改想法」），清空输入框并保存');
      await agent.assert('列表仍有这条划线的原文，操作变回「写想法」', { vision: true });

      await agent.act('点「写想法」，输入「E2E 更新后的想法」并保存');
    });

    test('核对笔记导出入口', async ({ agent }) => {
      await agent.act('打开应用的笔记页');
      await agent.assert('笔记页可见这条划线及「E2E 更新后的想法」', { vision: true });
      await agent.act('打开笔记导出菜单');
      await pause(600);
      await agent.assert('导出菜单中可见 Markdown 导出选项', { vision: true });
    });
  },
);
