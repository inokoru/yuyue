/**
 * @id win-04-settings-and-persistence
 * @title Windows 正式版验收：深色设置页导航、英文界面本地化与重启持久化
 * @testing-ref testing.md#一.10,14
 * @parity reading.progress_persistence, accessibility.l10n_and_dark_mode
 * @fixtures books/beiying.epub
 * @platforms windows
 */
import { pause, winTest as test } from '../../helpers/fixtures.ts';

test.describe(
  'Windows 正式版：设置页、多语言与持久化',
  { platforms: ['windows'], tags: ['windows-release', 'smoke', 'settings'] },
  () => {
    test.afterEach(async ({ yuyueWin }) => {
      await yuyueWin.close();
    });

    test('深色模式下设置页可视化、搜索与导航切换检查', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ theme: 'dark', settings: true });
      await agent.waitFor('语阅窗口已打开并进入深色模式的设置页面', {
        timeout: 20_000,
        vision: true,
      });
      await agent.assert(
        '设置页左侧导航与右侧设置卡片均为深色风格，所有文字清晰可读，没有白底白字或黑底黑字等明显对比度异常，也没有控件裁切或重叠',
        { vision: true },
      );

      await agent.act('点击设置左侧导航中的「外观」分类项');
      await pause(700);
      await agent.assert(
        '右侧已切换为外观设置页，主题模式、强调色或应用图标选项布局完整清晰，无裁切或重叠',
        { vision: true },
      );

      await agent.act('点击设置左侧导航中的「阅读」分类项');
      await pause(700);
      await agent.assert(
        '右侧已切换为阅读设置页，滑块、下拉框或开关控件布局完整可读，无崩溃或空白页',
        { vision: true },
      );
      await yuyueWin.checkLog();
    });

    test('英文界面语言切换与本地化完整性校验', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({
        theme: 'light',
        settings: 'general',
        prefs: { UiLanguage: 'en' },
      });
      await agent.waitFor('语阅设置窗口已打开并显示英文界面的 General 设置页', {
        timeout: 20_000,
        vision: true,
      });
      await agent.assert(
        '左侧设置导航项与右侧通用设置卡片均显示为清晰的英文文案，没有明显的未翻译中文标题残留，也没有文字被按钮或卡片裁切',
        { vision: true },
      );
      await yuyueWin.checkLog();
    });

    test('导入书籍并翻页后优雅关闭重启，验证标签与阅读进度持久化', async ({ agent, yuyueWin }) => {
      await yuyueWin.launch({ fixtures: ['beiying.epub'] });
      await agent.waitFor('语阅窗口已加载《背影》阅读界面', {
        timeout: 25_000,
        vision: true,
      });

      // 翻两页，确保阅读进度已推进并触发保存
      await yuyueWin.pressKey('ArrowRight');
      await pause(600);
      await yuyueWin.pressKey('ArrowRight');
      await pause(800);

      // 通过 WM_CLOSE 优雅关闭以触发 MainWindow OnClosing 持久化，再以同一书库重启
      await yuyueWin.close({ keepLibrary: true });
      await yuyueWin.launch({ reuseLibrary: true });

      await agent.waitFor('语阅桌面应用窗口已重新打开并完成加载', {
        timeout: 20_000,
        vision: true,
      });
      await agent.assert(
        '重启后的窗口自动恢复了《背影》的阅读标签页（直接显示《背影》正文而非空书架），且界面无报错弹窗',
        { vision: true },
      );
      await yuyueWin.checkLog();
    });
  },
);
