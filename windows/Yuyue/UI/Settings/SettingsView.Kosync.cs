using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Yuyue.Core;
using Yuyue.Design;
using Yuyue.UI.Controls;

namespace Yuyue.UI.Settings;

public sealed partial class SettingsView
{
    private void BuildKosyncSection(bool dark)
    {
        PageBodyStack.Children.Add(MakeSectionHeader("外部进度同步", dark));

        var kosyncExp = new FluentSettingsExpander(
            "KOReader 进度同步（KOSync）",
            _library.Kosync.StatusSummary(),
            "sync-arrows",
            initiallyExpanded: _library.Kosync.IsEnabled,
            dark: dark);
        AutomationProperties.SetAutomationId(kosyncExp, "yy.settings.sync.kosync");

        // Preset shortcuts (BookOrbit / KOReader / Komga) + optional OPDS inference
        var presetPanel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var urlBox = new TextBox
        {
            Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
            Width = 280,
            Text = _library.Prefs.KosyncServerUrl,
            PlaceholderText = "https://books.example.com/api/v1/koreader",
        };
        urlBox.TextChanged += (_, _) =>
        {
            _library.Prefs.KosyncServerUrl = (urlBox.Text ?? "").Trim();
            _library.SavePrefs();
        };

        void AddPresetBtn(string label, string template)
        {
            var btn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Content = L10n.T(label),
            };
            btn.Click += (_, _) =>
            {
                urlBox.Text = template;
                _library.Prefs.KosyncServerUrl = template;
                _library.SavePrefs();
            };
            presetPanel.Children.Add(btn);
        }
        AddPresetBtn("BookOrbit", "https://books.example.com/api/v1/koreader");
        AddPresetBtn("KOReader", "https://sync.koreader.rocks");
        AddPresetBtn("Komga", "https://komga.example.com/koreader");
        if (_library.Kosync.SuggestServerFromOpds() is { } suggested)
        {
            var inferBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
                Content = L10n.Tr($"从「{suggested.SourceName}」填入", $"Fill from \"{suggested.SourceName}\""),
            };
            inferBtn.Click += (_, _) =>
            {
                urlBox.Text = suggested.ServerUrl;
                _library.Prefs.KosyncServerUrl = suggested.ServerUrl;
                _library.SavePrefs();
            };
            presetPanel.Children.Add(inferBtn);
        }
        kosyncExp.AddKeyValueRow("常见服务", "BookOrbit 填 …/api/v1/koreader；Komga 填 …/koreader（用户名填 API 密钥）", presetPanel);
        kosyncExp.AddKeyValueRow("服务器地址", "支持 https:// 与局域网 http://，兼容 BookOrbit、KOReader、Komga、BookLore、Calibre-Web", urlBox);

        var userBox = new TextBox
        {
            Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
            Width = 280,
            Text = _library.Prefs.KosyncUsername,
            PlaceholderText = L10n.T("用户名（Komga 填 API 密钥）"),
        };
        userBox.TextChanged += (_, _) =>
        {
            _library.Prefs.KosyncUsername = (userBox.Text ?? "").Trim();
            _library.SavePrefs();
        };
        kosyncExp.AddKeyValueRow("用户名", null, userBox);

        var pwdBox = new PasswordBox
        {
            Style = (Style)Application.Current.Resources["YYCompactPasswordBoxStyle"],
            Width = 280,
            Password = _library.Secrets.Get(KosyncService.PasswordSecretKey) ?? "",
            PlaceholderText = L10n.T("密码（Komga 可留空）"),
        };
        pwdBox.PasswordChanged += (_, _) => _library.Secrets.Set(KosyncService.PasswordSecretKey, pwdBox.Password ?? "");
        kosyncExp.AddKeyValueRow("密码", "仅在本机 DPAPI 加密保存，不同步、不上传", pwdBox);

        var devBox = new TextBox
        {
            Style = (Style)Application.Current.Resources["YYSingleLineTextBoxStyle"],
            Width = 280,
            Text = string.IsNullOrWhiteSpace(_library.Prefs.KosyncDeviceName) ? Environment.MachineName : _library.Prefs.KosyncDeviceName,
            PlaceholderText = Environment.MachineName,
        };
        devBox.TextChanged += (_, _) =>
        {
            _library.Prefs.KosyncDeviceName = (devBox.Text ?? "").Trim();
            _library.SavePrefs();
        };
        kosyncExp.AddKeyValueRow("设备名", "推送到 BookOrbit / KOReader 时显示的设备名称", devBox);

        var matchCombo = new ComboBox { Width = 220 };
        (string Key, string Label)[] matchModes = [("binary", "文件内容指纹（推荐）"), ("filename", "文件名")];
        foreach (var (_, l) in matchModes) matchCombo.Items.Add(L10n.T(l));
        matchCombo.SelectedIndex = string.Equals(_library.Prefs.KosyncMatchMode, "filename", StringComparison.OrdinalIgnoreCase) ? 1 : 0;
        matchCombo.SelectionChanged += (_, _) =>
        {
            if (matchCombo.SelectedIndex >= 0 && matchCombo.SelectedIndex < matchModes.Length)
            {
                _library.Prefs.KosyncMatchMode = matchModes[matchCombo.SelectedIndex].Key;
                _library.SavePrefs();
            }
        };
        kosyncExp.AddKeyValueRow("书籍匹配", "默认按 KOReader partialMD5 指纹匹配，与 BookOrbit / Komga / OPDS 导入书一致", matchCombo);

        var actRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var connectBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYFluentAccentButtonStyle"],
            Content = L10n.T(_library.Kosync.IsEnabled ? "保存并重新验证" : "验证并启用"),
        };
        connectBtn.Click += async (_, _) =>
        {
            string rawUrl = (urlBox.Text ?? "").Trim();
            string rawUser = (userBox.Text ?? "").Trim();
            string rawPwd = pwdBox.Password ?? "";
            string rawDev = (devBox.Text ?? "").Trim();
            var mode = KosyncService.ParseMatchMode(_library.Prefs.KosyncMatchMode);
            if (string.IsNullOrWhiteSpace(rawUrl) || string.IsNullOrWhiteSpace(rawUser))
            {
                _ownerWindow.ShowToast("请先填写服务器地址和用户名");
                return;
            }
            connectBtn.IsEnabled = false;
            connectBtn.Content = L10n.T("正在验证…");
            try
            {
                string normalized = await _library.Kosync.TestConnectionAsync(rawUrl, rawUser, rawPwd, rawDev, mode);
                if (_disposed) return;
                _library.Prefs.KosyncServerUrl = normalized;
                _library.Prefs.KosyncUsername = rawUser;
                _library.Prefs.KosyncDeviceName = rawDev;
                _library.Prefs.KosyncEnabled = true;
                _library.Secrets.Set(KosyncService.PasswordSecretKey, rawPwd);
                _library.SavePrefs();
                _ownerWindow.ShowToast("已连接 KOReader 进度同步服务");
                _ = _library.Kosync.SyncAllAsync(force: false);
                if (_activePage == "sync") RenderActivePage();
            }
            catch (Exception ex)
            {
                if (!_disposed)
                    _ownerWindow.ShowToast(KosyncService.FormatError(ex));
            }
            finally
            {
                connectBtn.IsEnabled = true;
                connectBtn.Content = L10n.T(_library.Kosync.IsEnabled ? "保存并重新验证" : "验证并启用");
            }
        };
        actRow.Children.Add(connectBtn);

        if (_library.Kosync.IsEnabled)
        {
            var syncNowBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                Content = L10n.T("立即同步进度"),
            };
            syncNowBtn.Click += async (_, _) =>
            {
                syncNowBtn.IsEnabled = false;
                try
                {
                    await _library.Kosync.SyncAllAsync(force: true);
                    if (!_disposed)
                    {
                        _ownerWindow.ShowToast(_library.Kosync.StatusSummary());
                        if (_activePage == "sync") RenderActivePage();
                    }
                }
                finally
                {
                    syncNowBtn.IsEnabled = true;
                }
            };
            actRow.Children.Add(syncNowBtn);

            var disableBtn = new Button
            {
                Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                Content = L10n.T("停用"),
                Foreground = ThemeHelper.Brush(ThemeHelper.Palette(dark).Danger),
            };
            disableBtn.Click += (_, _) =>
            {
                _library.Prefs.KosyncEnabled = false;
                _library.SavePrefs();
                _ownerWindow.ShowToast("已停用 KOReader 进度同步");
                if (_activePage == "sync") RenderActivePage();
            };
            actRow.Children.Add(disableBtn);
        }

        kosyncExp.AddKeyValueRow("连接与同步", "仅同步阅读进度，可与上方网盘同步同时开启；远端进度较新时会弹出确认卡片", actRow);
        PageBodyStack.Children.Add(kosyncExp);
    }
}
