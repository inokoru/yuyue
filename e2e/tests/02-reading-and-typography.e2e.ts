/**
 * @id 02-reading-and-typography
 * @title 打开阅读、翻页、目录跳转与纸张字号排版持久化
 * @testing-ref testing.md#一.5-6,10
 * @parity reading.pagination, reading.typography, reading.progress_persistence
 * @fixtures books/hongloumeng.epub
 * @platforms windows, macos, android, ios
 */
import { describe, test } from 'e2e';
import { ALL_NATIVE_PLATFORMS, pause } from '../helpers/fixtures.ts';

describe(
  '02 打开阅读、翻页、目录跳转与纸张字号排版持久化',
  { platforms: ALL_NATIVE_PLATFORMS, tags: ['layer4', 'reading', 'typography'], serial: true },
  () => {
    test('打开书页并验证翻页与目录跳转', async ({ app, agent }) => {
      await app.open();
      await agent.act('从书架打开《红楼梦》（若尚未导入则先导入测试夹具中的 hongloumeng.epub，若已在阅读页则直接继续）');
      await pause(1200);
      await agent.assert('正文排版完整清晰，文字不贴边、不裁切', { vision: true });

      await agent.act('向后翻两页');
      await pause(800);
      await agent.assert('页面内容已前进到新的一页', { vision: true });

      await agent.act('打开目录面板，选择第三回跳转');
      await pause(1000);
      await agent.assert('正文已跳转到第三回章节内容，且没有排版错乱', { vision: true });
    });

    test('切换纸张主题与字号并验证重启后持久化', async ({ app, agent }) => {
      await agent.act('打开排版设置（Aa），切换为「纸本」暖色纸张并将字号调大两档');
      await agent.assert('书页背景变为暖纸色调，正文字体明显变大且仍然按整页对齐', { vision: true });

      await agent.act('关闭排版面板，切换回暗黑纸张后再切回纸本暖色纸张');
      await agent.assert('页面背景与文字对比度清晰可读，无闪白或文字不可见', { vision: true });

      await app.restart();
      await agent.assert(
        '重新打开应用后仍保留《红楼梦》的阅读进度（或重新打开《红楼梦》仍停留在第三回附近）且纸本暖色纸张与调大的字号未重置',
        { vision: true },
      );
    });
  },
);
