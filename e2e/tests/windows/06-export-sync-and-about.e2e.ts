/**
 * @id win-06-export-sync-and-about
 * @title Windows 正式版验收：笔记导出品牌图标、同步与数据快照、关于藏书票与手写签名
 * @testing-ref testing.md#一.8,13,五.1,六.8
 * @parity notes.export, sync.webdav_and_conflict, sync.snapshot_backup, accessibility.l10n_and_dark_mode
 * @fixtures
 * @platforms windows
 */
import { pause, winTest as test } from '../../helpers/fixtures.ts';

test.describe(
  'Windows 正式版：导出、同步与关于页',
  { platforms: ['windows'], tags: ['windows-release', 'settings', 'export'] },
  () => {
    test.afterEach(async ({ yuyueWin }) => {
      await yuyueWin.close();
    });

    test('浅色与深色模式「笔记导出」四款品牌图标与卡片一致性校验', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ theme: 'light', settings: 'export' });
      await agent.waitFor('语阅设置窗口已打开浅色模式的「笔记导出」页面', {
        timeout: 20_000,
        vision: true,
      });
      await agent.assert(
        '页面依次显示 Obsidian、flomo、Notion、新枝四个导出目标卡片，四个左侧品牌图标均为尺寸统一、带清晰细边框的圆角白色方砖图标，新枝图标轮廓清晰端正、没有被裁断或发虚变形，整体排版整齐',
        { vision: true },
      );

      await yuyueWin.close();
      await yuyueWin.launch({ theme: 'dark', settings: 'export' });
      await agent.waitFor('语阅设置窗口已打开深色模式的「笔记导出」页面', {
        timeout: 20_000,
        vision: true,
      });
      await agent.assert(
        '深色模式下 Obsidian、flomo、Notion、新枝四个导出卡片背景为深色且文字清晰可读，四个品牌图标均为风格统一的圆角方砖图标，没有出现尖角方框或突兀不一致的底色',
        { vision: true },
      );
      await yuyueWin.checkLog();
    });

    test('「同步」与「数据」快照备份恢复入口完整性校验', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ theme: 'light', settings: 'sync' });
      await agent.waitFor('语阅设置窗口已打开「同步」页面', {
        timeout: 20_000,
        vision: true,
      });
      await agent.assert(
        '同步页面清晰展示「同步方式」卡片与下拉选择框（当前为「停止同步」），卡片排版工整无报错',
        { vision: true },
      );

      await agent.act('点击「同步方式」右侧下拉框，在展开列表中选择「WebDAV（坚果云、群晖、Nextcloud…）」');
      await pause(800);
      await agent.assert(
        '页面展开了 WebDAV 同步配置项（包含服务器地址、账号/邮箱或检查连接按钮），排版工整无报错',
        { vision: true },
      );

      await agent.act('点击左侧设置导航栏中的「数据」分类项');
      await pause(700);
      await agent.assert(
        '数据页面清晰展示整库数据快照（.yuyue）的导出与导入恢复入口，按钮完整无遮挡',
        { vision: true },
      );
      await yuyueWin.checkLog();
    });

    test('「关于」双栏藏书票排版与点击手写签名校验（浅色与深色）', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ theme: 'light', settings: 'about' });
      await agent.waitFor('语阅设置窗口已打开浅色模式的「关于」页面', {
        timeout: 20_000,
        vision: true,
      });
      await agent.assert(
        '关于页面为左右双栏布局：左侧为藏书票名片，包含「阅」印章、宋体「语阅」、副标题「Yuyue for Windows」、版本号以及底部「by nowtin · GPL-3.0」，此时底部上方默认未绘制手写铅笔签名（留白干净）；右侧为版本更新、反馈等 Fluent 2 设置卡片，整体雅致对齐、无文字溢出或重叠',
        { vision: true },
      );

      await agent.act('点击左侧藏书票卡片底部的「GPL-3.0」标签以触发手写签名');
      await pause(2200);
      await agent.assert(
        '点击后左侧藏书票「by nowtin · GPL-3.0」上方已完整绘出手写铅笔签名，清晰自然无裁切',
        { vision: true },
      );

      await yuyueWin.close();
      await yuyueWin.launch({ theme: 'dark', settings: 'about' });
      await agent.waitFor('语阅设置窗口已打开深色模式的「关于」页面', {
        timeout: 20_000,
        vision: true,
      });
      await agent.assert(
        '深色模式下关于页左右双栏藏书票与右侧设置卡片对比度均清晰优雅，「Yuyue for Windows」与「by nowtin · GPL-3.0」清晰可见，且默认未绘制手写签名、无白底残留或裁切',
        { vision: true },
      );

      await agent.act('点击左侧藏书票卡片底部的「GPL-3.0」标签以触发手写签名');
      await pause(2200);
      await agent.assert(
        '深色模式下点击后「by nowtin · GPL-3.0」上方已绘出清晰可见的浅色手写铅笔签名，无裁切或错位',
        { vision: true },
      );
      await yuyueWin.checkLog();
    });
  },
);
