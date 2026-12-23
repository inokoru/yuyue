/**
 * @id 04-tts-listen-and-sleep
 * @title 朗读启动、墨线逐句推进与睡眠定时设置
 * @testing-ref testing.md#二.1-3
 * @parity listening.tts_and_ink, listening.sleep_timer
 * @fixtures books/beiying.epub
 * @platforms windows, macos, android, ios
 */
import { describe, test } from 'e2e';
import { ALL_NATIVE_PLATFORMS, pause } from '../helpers/fixtures.ts';

describe(
  '04 朗读启动、墨线逐句推进与睡眠定时设置',
  { platforms: ALL_NATIVE_PLATFORMS, tags: ['layer4', 'listening', 'tts'], serial: true },
  () => {
    test('开始朗读并检查墨线跟读与播控条', async ({ app, agent }) => {
      await app.open();
      await agent.act('打开《背影》阅读页（若未导入则先导入测试夹具中的 beiying.epub）并点击朗读播放按钮');
      await pause(1800);
      await agent.assert(
        '界面显示正在朗读的播放控制条或悬浮胶囊（带暂停按钮），且正文中出现当前朗读句子的高亮标记（默认文字变色或当前所选高亮样式）',
        { vision: true },
      );

      await agent.act('点击下一句按钮');
      await pause(1000);
      await agent.assert('正文中的当前朗读句高亮标记向前移动到后续句子', { vision: true });
    });

    test('设置本章结束睡眠定时并暂停', async ({ agent }) => {
      await agent.act('打开睡眠定时选项，选择「本章结束」');
      await pause(800);
      await agent.assert('播控条或定时按钮显示已开启「本章结束」定时状态', { vision: true });

      await agent.act('点击暂停按钮停止朗读');
      await pause(500);
      await agent.assert('播放状态切换为已暂停', { vision: true });
    });
  },
);
