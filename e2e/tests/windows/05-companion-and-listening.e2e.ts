/**
 * @id win-05-companion-and-listening
 * @title Windows 正式版验收：书伴目录搜索、朗读音色工作台、隐藏恢复与播控条
 * @testing-ref testing.md#二.1-2,6,六.7
 * @parity companion.qa_and_commands, listening.local_and_cloud_voices, listening.tts_and_ink, listening.sleep_timer
 * @fixtures books/beiying.epub
 * @platforms windows
 */
import { pause, winTest as test } from '../../helpers/fixtures.ts';

test.describe(
  'Windows 正式版：书伴与朗读视觉交互',
  { platforms: ['windows'], tags: ['windows-release', 'settings', 'listening'] },
  () => {
    test.afterEach(async ({ yuyueWin }) => {
      await yuyueWin.close();
    });

    test('书伴服务商列表与「添加服务商」分类搜索弹窗校验', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ theme: 'light', settings: 'companion' });
      await agent.waitFor('语阅设置窗口已打开「书伴」页面', {
        timeout: 20_000,
        vision: true,
      });
      await agent.assert(
        '页面显示已添加的服务商卡片与「添加服务商」入口，没有长长的扁平下拉列表，卡片排版清晰无遮挡',
        { vision: true },
      );

      await agent.act('点击带有加号图标与「添加服务商…」文字的设置卡片');
      await pause(800);
      await agent.assert(
        '弹出「添加书伴服务商」弹窗，包含搜索框、顶部一键登录卡片（如 OpenRouter）、多列网格的服务商分类卡片以及底部的「自己添加」入口，整体无裁切或文字重叠',
        { vision: true },
      );

      await agent.act('在弹窗顶部搜索框中输入 DeepSeek');
      await pause(600);
      await agent.assert('搜索结果准确过滤出 DeepSeek 卡片，其他不相关服务商已隐藏', {
        vision: true,
      });

      await yuyueWin.pressKey('Escape');
      await pause(400);
      await yuyueWin.checkLog();
    });

    test('朗读页首屏默认声音、音色试听工作台与声音来源目录校验', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ theme: 'light', settings: 'listening' });
      await agent.waitFor('语阅设置窗口已打开「朗读」页面', {
        timeout: 20_000,
        vision: true,
      });
      await agent.assert(
        '页面首屏上方显示「默认声音与语速」（包含中文书、英文书卡片和试听/换声音按钮以及语速调节），下方显示「声音来源」及「添加声音来源」入口，排版清晰无重叠',
        { vision: true },
      );

      await agent.act('点击中文书卡片右侧的「换声音…」按钮');
      await pause(900);
      await agent.assert(
        '弹出选声试听工作台，包含试听句条（带换一句/场景）、搜索与中英文筛选、以及分组排列的可试听声音列表，界面采用克制的 Fluent 2 暖纸风格与小圆角控件，没有突兀的大胶囊药丸按钮或控件错位',
        { vision: true },
      );

      await yuyueWin.pressKey('Escape');
      await pause(600);

      await agent.act('点击声音来源列表底部带有加号与「添加声音来源…」文字的设置卡片');
      await pause(900);
      await agent.assert(
        '弹出「添加声音来源」目录弹窗，按免费在线/海外云端/本机局域网等分类以多列网格展示，底部有自定义语音接口入口，无视觉裁切',
        { vision: true },
      );

      await yuyueWin.pressKey('Escape');
      await pause(400);
      await yuyueWin.checkLog();
    });

    test('在线声音隐藏后可从朗读页一键恢复', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ theme: 'dark', settings: 'listening' });
      await agent.waitFor('语阅深色模式设置窗口已打开「朗读」页面，声音来源列表中可见「微软 Edge」卡片', {
        timeout: 20_000,
        vision: true,
      });

      await agent.act('点击微软 Edge 卡片最右侧的「隐藏」文字按钮');
      await pause(800);
      await agent.assert(
        '「声音来源」列表中已不再显示「微软 Edge」卡片，且在「声音来源」分组标题行右侧、「扫描本机声音」左侧出现了「恢复在线声音」文字按钮',
        { vision: true },
      );

      await agent.act('点击「声音来源」分组标题行右侧、位于「扫描本机声音」左侧的「恢复在线声音」文字按钮');
      await pause(900);
      await agent.assert('微软 Edge 卡片已恢复回到声音来源列表中，深色模式对比度清晰可读', {
        vision: true,
      });
      await yuyueWin.checkLog();
    });

    test('阅读器底部停靠朗读控制条（选声、语速、定时）视觉与交互校验', async ({ agent, yuyueWin }) => {
      // 显式指定停靠模式（默认已切为悬浮胶囊），稳定校验完整播控条与统一定时入口
      await yuyueWin.launch({
        theme: 'light',
        fixtures: ['beiying.epub'],
        prefs: { ReaderBottomBarMode: 'docked' },
      });
      await agent.waitFor('语阅窗口已打开《背影》阅读界面并显示中文正文', {
        timeout: 25_000,
        vision: true,
      });

      await agent.act('点击阅读器顶部工具栏中的朗读/播放按钮开启底部朗读条');
      await pause(1500);
      await agent.assert(
        '窗口底部出现停靠式朗读播控条，清晰可见播放/暂停按钮、当前声音名称按钮、语速按钮（如 1.0×）与定时图标按钮（未定时为时钟图标），没有遮挡顶部工具栏或产生布局错乱',
        { vision: true },
      );

      await agent.act('点击底部播控条上的定时按钮（时钟图标，Tooltip 为「定时」）');
      await pause(600);
      await agent.assert('弹出定时浮层，包含睡眠定时（如「本页读完」「本章结束」与分钟选项）及休息提醒选项，清晰可读', {
        vision: true,
      });

      await yuyueWin.pressKey('Escape');
      await pause(400);
      await yuyueWin.checkLog();
    });
  },
);
