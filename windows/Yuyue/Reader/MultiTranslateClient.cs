using System.Diagnostics;
using System.Net.Http;
using System.Text;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.UI;
using Yuyue.Core;
using Yuyue.Design;

namespace Yuyue.Reader;

public sealed record TranslateSingleOutcome(
    bool Ok,
    string[] Translations,
    string? DetectedLang,
    string? Phonetic,
    TranslateDictSense[] Dict,
    int LatencyMs,
    string? ErrorMessage);

/// <summary>
/// Windows 多引擎翻译 HTTP 客户端（含 Microsoft Edge JWT 缓存、批量并发调度与结构化错误分流）。
/// </summary>
public sealed class MultiTranslateClient
{
    public static readonly MultiTranslateClient Shared = new();

    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(14) };
    private readonly SemaphoreSlim _tokenLock = new(1, 1);
    private string? _edgeToken;
    private DateTimeOffset _edgeTokenExpiry = DateTimeOffset.MinValue;

    private async Task<string> FetchEdgeTokenAsync(bool forceRefresh, CancellationToken ct)
    {
        await _tokenLock.WaitAsync(ct);
        try
        {
            if (!forceRefresh && !string.IsNullOrEmpty(_edgeToken) && _edgeTokenExpiry > DateTimeOffset.UtcNow)
                return _edgeToken;

            var spec = YuyueCoreMethods.TranslateEdgeAuthRequest();
            using var req = BuildHttpMessage(spec);
            using var resp = await Http.SendAsync(req, ct);
            string raw = (await resp.Content.ReadAsStringAsync(ct)).Trim();
            if (!resp.IsSuccessStatusCode || string.IsNullOrEmpty(raw))
                throw new HttpRequestException($"HTTP {(int)resp.StatusCode}");

            _edgeToken = raw;
            _edgeTokenExpiry = DateTimeOffset.UtcNow.AddMinutes(8);
            return raw;
        }
        finally
        {
            _tokenLock.Release();
        }
    }

    private static HttpRequestMessage BuildHttpMessage(TranslateHttpRequest spec)
    {
        var msg = new HttpRequestMessage(new HttpMethod(spec.Method), spec.Url);
        string? contentType = null;
        foreach (var h in spec.Headers)
        {
            if (h.Name.Equals("Host", StringComparison.OrdinalIgnoreCase)) continue;
            if (h.Name.Equals("Content-Type", StringComparison.OrdinalIgnoreCase))
            {
                contentType = h.Value;
                continue;
            }
            msg.Headers.TryAddWithoutValidation(h.Name, h.Value);
        }
        if (!string.IsNullOrEmpty(spec.Body) && !spec.Method.Equals("GET", StringComparison.OrdinalIgnoreCase))
        {
            var content = new StringContent(spec.Body, Encoding.UTF8);
            if (!string.IsNullOrWhiteSpace(contentType))
            {
                content.Headers.Remove("Content-Type");
                content.Headers.TryAddWithoutValidation("Content-Type", contentType);
            }
            msg.Content = content;
        }
        return msg;
    }

    public async Task<TranslateSingleOutcome> ExecuteAsync(
        TranslateProviderConfig provider,
        TranslateCredentials credentials,
        string[] texts,
        string sourceLang,
        string targetLang,
        CancellationToken ct = default)
    {
        var sw = Stopwatch.StartNew();
        var first = await ExecuteOnceAsync(provider, credentials, texts, sourceLang, targetLang, forceRefreshToken: false, ct);
        if (!first.Ok && provider.Kind == TranslateProviderKind.MicrosoftEdge && first.RetriableAuth)
        {
            var retried = await ExecuteOnceAsync(provider, credentials, texts, sourceLang, targetLang, forceRefreshToken: true, ct);
            return retried.ToOutcome((int)Math.Max(1, sw.ElapsedMilliseconds));
        }
        return first.ToOutcome((int)Math.Max(1, sw.ElapsedMilliseconds));
    }

    private readonly record struct Attempt(bool Ok, TranslateParseResult? Parsed, string? ErrorMessage, bool RetriableAuth)
    {
        public TranslateSingleOutcome ToOutcome(int ms) => new(
            Ok,
            Parsed?.Translations ?? [],
            Parsed?.DetectedLang,
            Parsed?.Phonetic,
            Parsed?.Dict ?? [],
            ms,
            ErrorMessage);
    }

    private async Task<Attempt> ExecuteOnceAsync(
        TranslateProviderConfig provider,
        TranslateCredentials credentials,
        string[] texts,
        string sourceLang,
        string targetLang,
        bool forceRefreshToken,
        CancellationToken ct)
    {
        var creds = credentials;
        if (provider.Kind == TranslateProviderKind.MicrosoftEdge)
        {
            try
            {
                string token = await FetchEdgeTokenAsync(forceRefreshToken, ct);
                creds = creds with { BearerToken = token };
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception ex)
            {
                return new(false, null, $"{L10n.T("获取微软翻译令牌失败：")}{ex.Message}", false);
            }
        }

        TranslateHttpRequest spec;
        try
        {
            spec = YuyueCoreMethods.TranslateBuildRequest(
                provider,
                creds,
                texts,
                sourceLang,
                targetLang,
                DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        }
        catch (Exception ex)
        {
            return new(false, null, ex.Message, false);
        }

        try
        {
            using var msg = BuildHttpMessage(spec);
            using var resp = await Http.SendAsync(msg, ct);
            ushort status = (ushort)Math.Clamp((int)resp.StatusCode, 0, 65535);
            string body = await resp.Content.ReadAsStringAsync(ct);
            var parsed = YuyueCoreMethods.TranslateParseResponse(
                provider.Kind,
                provider.ResultJsonPath,
                status,
                body,
                (uint)texts.Length);
            if (parsed.Ok)
                return new(true, parsed, null, false);
            return new(false, parsed, FormatError(parsed, status), parsed.ErrorKind == TranslateErrorKind.AuthFailed);
        }
        catch (OperationCanceledException) { throw; }
        catch (Exception ex)
        {
            return new(false, null, ex.Message, false);
        }
    }

    public static string FormatError(TranslateParseResult parsed, ushort status)
    {
        string kindMsg = parsed.ErrorKind switch
        {
            TranslateErrorKind.AuthFailed => L10n.T("鉴权失败，请检查密钥配置"),
            TranslateErrorKind.RateLimited => L10n.T("请求过于频繁，请稍后重试"),
            TranslateErrorKind.QuotaExceeded => L10n.T("免费额度或账户配额已用尽"),
            TranslateErrorKind.UnsupportedLanguage => L10n.T("当前引擎不支持此语言方向"),
            TranslateErrorKind.BadRequest => L10n.T("请求参数或规则模板有误"),
            TranslateErrorKind.ServerError => L10n.T("翻译服务端暂时不可用"),
            TranslateErrorKind.InvalidResponse => L10n.T("返回格式解析失败"),
            _ => $"{L10n.T("请求失败")}（HTTP {status}）",
        };
        string? raw = parsed.ErrorMessage?.Trim();
        return string.IsNullOrEmpty(raw) ? kindMsg : $"{kindMsg}：{raw}";
    }

    public static bool SupportsNativeBatch(TranslateProviderKind kind) =>
        kind is TranslateProviderKind.MicrosoftEdge
            or TranslateProviderKind.TencentTmt
            or TranslateProviderKind.DeepLFree;

    public async Task<(string?[] Results, string? Error)> TranslateBatchAsync(
        TranslateProviderConfig provider,
        TranslateCredentials creds,
        string[] texts,
        string targetLang,
        CancellationToken ct = default)
    {
        var results = new string?[texts.Length];
        if (texts.Length == 0) return (results, null);
        string? lastErr = null;

        if (SupportsNativeBatch(provider.Kind))
        {
            for (int offset = 0; offset < texts.Length; offset += 12)
            {
                ct.ThrowIfCancellationRequested();
                var slice = texts.Skip(offset).Take(12).ToArray();
                var res = await ExecuteAsync(provider, creds, slice, "auto", targetLang, ct);
                if (res.Ok)
                {
                    for (int i = 0; i < res.Translations.Length && offset + i < results.Length; i++)
                        results[offset + i] = res.Translations[i];
                }
                else
                {
                    lastErr = res.ErrorMessage;
                    break;
                }
            }
        }
        else
        {
            for (int offset = 0; offset < texts.Length; offset += 4)
            {
                ct.ThrowIfCancellationRequested();
                var slice = texts.Skip(offset).Take(4).ToArray();
                var tasks = slice.Select(t => ExecuteAsync(provider, creds, [t], "auto", targetLang, ct)).ToArray();
                var batch = await Task.WhenAll(tasks);
                bool anyOk = false;
                for (int i = 0; i < batch.Length; i++)
                {
                    if (batch[i].Ok && batch[i].Translations.Length > 0)
                    {
                        results[offset + i] = batch[i].Translations[0];
                        anyOk = true;
                    }
                    else if (lastErr is null)
                    {
                        lastErr = batch[i].ErrorMessage;
                    }
                }
                if (!anyOk) break;
            }
        }
        return (results, lastErr);
    }
}

/// <summary>
/// Bob 风格多引擎翻译浮窗与引擎配置对话框（方向 ①：品牌圆点 + 极简纯图标底栏）。
/// </summary>
public static class TranslateUI
{
    private static readonly (string Code, string Label)[] Targets =
    [
        ("zh-Hans", "简体中文"),
        ("zh-Hant", "繁體中文"),
        ("en", "English"),
        ("ja", "日本語"),
        ("ko", "한국어"),
        ("fr", "Français"),
        ("de", "Deutsch"),
        ("es", "Español"),
    ];

    public static Border CreateProviderOrb(TranslateProviderKind? kind, bool dark, double size = 20, bool companionAi = false)
    {
        (string glyph, Color tint) = companionAi
            ? ("✦", Color.FromArgb(255, 124, 58, 237))
            : kind switch
            {
                TranslateProviderKind.MicrosoftEdge => ("M", Color.FromArgb(255, 0, 131, 115)),
                TranslateProviderKind.GoogleFree => ("G", Color.FromArgb(255, 66, 133, 244)),
                TranslateProviderKind.Lingva => ("L", Color.FromArgb(255, 99, 102, 241)),
                TranslateProviderKind.TencentTmt => ("腾", Color.FromArgb(255, 0, 110, 255)),
                TranslateProviderKind.DeepLFree => ("D", dark ? Color.FromArgb(255, 96, 165, 250) : Color.FromArgb(255, 15, 43, 70)),
                TranslateProviderKind.CustomHttp => ("{}", Color.FromArgb(255, 5, 150, 105)),
                _ => ("译", Color.FromArgb(255, 71, 85, 105)),
            };

        var bg = Color.FromArgb(dark ? (byte)56 : (byte)30, tint.R, tint.G, tint.B);
        var stroke = Color.FromArgb(dark ? (byte)92 : (byte)54, tint.R, tint.G, tint.B);
        return new Border
        {
            Width = size,
            Height = size,
            CornerRadius = new CornerRadius(size / 2),
            Background = new SolidColorBrush(bg),
            BorderBrush = new SolidColorBrush(stroke),
            BorderThickness = new Thickness(0.75),
            Child = new TextBlock
            {
                Text = glyph,
                FontSize = glyph.Length > 1 ? Math.Round(size * 0.38) : Math.Round(size * 0.48),
                FontWeight = FontWeights.SemiBold,
                Foreground = new SolidColorBrush(tint),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
            },
        };
    }

    public static string ProviderSubtitle(LibraryService library, TranslateProviderConfig p) => p.Kind switch
    {
        TranslateProviderKind.MicrosoftEdge => L10n.T("免配置免费 · 支持整页批量翻译"),
        TranslateProviderKind.GoogleFree => string.IsNullOrWhiteSpace(p.Endpoint) ? L10n.T("免配置免费 · 可配置镜像地址") : p.Endpoint,
        TranslateProviderKind.Lingva => string.IsNullOrWhiteSpace(p.Endpoint) ? "https://lingva.ml" : p.Endpoint,
        TranslateProviderKind.TencentTmt => library.GetTranslateCredentials(p.Id).ApiKey.Length == 0 ? L10n.T("腾讯云 500万字/月免费 · 未填密钥") : L10n.T("腾讯云 TMT · 已配置本机密钥"),
        TranslateProviderKind.DeepLFree => library.GetTranslateCredentials(p.Id).ApiKey.Length == 0 ? L10n.T("DeepL 50万字/月免费 · 未填密钥") : L10n.T("DeepL API · 已配置本机密钥"),
        TranslateProviderKind.CustomHttp => p.Endpoint,
        _ => "",
    };

    public static async Task ShowBobTranslateDialogAsync(
        XamlRoot xamlRoot,
        LibraryService library,
        string initialText,
        string? bookLanguage,
        string bookId,
        uint currentSection,
        bool dark,
        Action<string>? showFeedback = null,
        Action? openSettings = null)
    {
        var p = ThemeHelper.Palette(dark);
        var tc = ThemeHelper.TintColors(library.Prefs.Tint, dark);
        string defaultTarget = YuyueCoreMethods.TranslateDetectTargetLang(
            initialText.Trim(),
            bookLanguage,
            !L10n.IsEnglish,
            L10n.IsTraditional);

        var targetCombo = new ComboBox { MinWidth = 116 };
        foreach (var (_, lbl) in Targets) targetCombo.Items.Add(lbl);
        targetCombo.SelectedIndex = Math.Max(0, Array.FindIndex(Targets, x => x.Code == defaultTarget));

        var sourceBox = new TextBox
        {
            Text = initialText.Trim(),
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MaxHeight = 88,
            FontSize = 13,
        };
        var resultsStack = new StackPanel { Spacing = 0 };
        string? primaryTranslation = null;
        CancellationTokenSource? runCts = null;

        void CopyText(string txt, string notice)
        {
            var dp = new DataPackage();
            dp.SetText(txt);
            Clipboard.SetContent(dp);
            showFeedback?.Invoke(notice);
        }

        async Task RunAllAsync()
        {
            try { runCts?.Cancel(); runCts?.Dispose(); } catch { }
            var cts = new CancellationTokenSource();
            runCts = cts;
            var ct = cts.Token;

            string query = sourceBox.Text.Trim();
            if (string.IsNullOrEmpty(query)) return;
            string targetLang = Targets[Math.Clamp(targetCombo.SelectedIndex, 0, Targets.Length - 1)].Code;
            string targetLabel = Targets[Math.Clamp(targetCombo.SelectedIndex, 0, Targets.Length - 1)].Label;

            primaryTranslation = null;
            resultsStack.Children.Clear();

            // 1. Optional local MDict hit for short phrases
            if (query.Length <= 48 && query.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Length <= 2)
            {
                string cleaned = query.Trim('“', '”', '"', '\'', '‘', '’', ',', '.', ';', ':', '!', '?', '(', ')');
                var hit = library.LookUpWordRich(cleaned);
                if (hit is not null && !string.IsNullOrWhiteSpace(hit.Summary))
                {
                    var dictCard = new StackPanel
                    {
                        Spacing = 4,
                        Padding = new Thickness(12, 8, 12, 8),
                        Background = ThemeHelper.Brush(p.Inset),
                    };
                    dictCard.Children.Add(new TextBlock
                    {
                        Text = $"{hit.Headword}  ·  {hit.Source}",
                        FontSize = 12,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = ThemeHelper.Brush(p.T1),
                    });
                    dictCard.Children.Add(new TextBlock
                    {
                        Text = hit.Summary,
                        FontSize = 12,
                        Foreground = ThemeHelper.Brush(p.T2),
                        TextWrapping = TextWrapping.Wrap,
                        MaxLines = 3,
                    });
                    resultsStack.Children.Add(dictCard);
                    resultsStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
                }
            }

            var providers = library.GetTranslateProviders().Where(x => x.Enabled).ToArray();
            for (int i = 0; i < providers.Length; i++)
            {
                if (i > 0) resultsStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
                var prov = providers[i];
                var bodyText = new TextBlock
                {
                    Text = L10n.T("翻译中…"),
                    FontSize = 13,
                    Foreground = ThemeHelper.Brush(p.T3),
                    TextWrapping = TextWrapping.Wrap,
                    IsTextSelectionEnabled = true,
                };
                var metaText = new TextBlock { FontSize = 10.5, Foreground = ThemeHelper.Brush(p.T3), VerticalAlignment = VerticalAlignment.Center };
                var copyBtn = new Button
                {
                    Visibility = Visibility.Collapsed,
                    Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
                    Content = YYIcons.Make("share", 12, ThemeHelper.Brush(p.T2)),
                };
                ToolTipService.SetToolTip(copyBtn, L10n.T("复制此条译文"));
                string? rowResult = null;
                copyBtn.Click += (_, _) => { if (!string.IsNullOrEmpty(rowResult)) CopyText(rowResult, L10n.T("已复制译文")); };

                var rowHeader = new Grid { ColumnSpacing = 7 };
                rowHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                rowHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                rowHeader.Children.Add(CreateProviderOrb(prov.Kind, dark, size: 20));
                var nameTb = new TextBlock { Text = prov.Name, FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(nameTb, 1);
                rowHeader.Children.Add(nameTb);
                Grid.SetColumn(metaText, 2);
                rowHeader.Children.Add(metaText);
                Grid.SetColumn(copyBtn, 3);
                rowHeader.Children.Add(copyBtn);

                var section = new StackPanel { Spacing = 6, Padding = new Thickness(4, 10, 4, 10) };
                section.Children.Add(rowHeader);
                section.Children.Add(bodyText);
                resultsStack.Children.Add(section);

                _ = Task.Run(async () =>
                {
                    var outcome = await MultiTranslateClient.Shared.ExecuteAsync(
                        prov,
                        library.GetTranslateCredentials(prov.Id),
                        [query],
                        "auto",
                        targetLang,
                        ct);
                    if (ct.IsCancellationRequested) return;
                    resultsStack.DispatcherQueue.TryEnqueue(() =>
                    {
                        if (ct.IsCancellationRequested) return;
                        if (outcome.Ok && outcome.Translations.Length > 0)
                        {
                            rowResult = outcome.Translations[0];
                            primaryTranslation ??= rowResult;
                            bodyText.Text = rowResult;
                            bodyText.Foreground = ThemeHelper.Brush(p.T1);
                            metaText.Text = $"{outcome.LatencyMs} ms";
                            copyBtn.Visibility = Visibility.Visible;
                        }
                        else
                        {
                            bodyText.Text = outcome.ErrorMessage ?? L10n.T("翻译失败");
                            bodyText.Foreground = ThemeHelper.Brush(p.Danger);
                        }
                    });
                }, ct);
            }

            // Optional Companion AI section (onDemand / auto)
            string aiMode = library.Prefs.TranslateAiMode;
            if (library.Companion.IsConfigured && !string.Equals(aiMode, "off", StringComparison.OrdinalIgnoreCase))
            {
                if (providers.Length > 0)
                    resultsStack.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });

                var aiBody = new TextBlock { FontSize = 13, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
                var aiTriggerBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYFluentButtonStyle"],
                    Content = L10n.T("调用书伴 AI 精翻"),
                    FontSize = 11.5,
                    Height = 28,
                };
                async Task RunAiAsync()
                {
                    aiTriggerBtn.Visibility = Visibility.Collapsed;
                    aiBody.Text = L10n.T("翻译中…");
                    aiBody.Foreground = ThemeHelper.Brush(p.T3);
                    aiBody.Visibility = Visibility.Visible;
                    try
                    {
                        string tr = await library.Companion.ChatAsync(
                            query,
                            $"Translate the following excerpt naturally and accurately into {targetLabel}. Output only the translation.");
                        if (ct.IsCancellationRequested) return;
                        string clean = tr.Trim();
                        primaryTranslation ??= clean;
                        aiBody.Text = clean;
                        aiBody.Foreground = ThemeHelper.Brush(p.T1);
                    }
                    catch (Exception ex)
                    {
                        if (ct.IsCancellationRequested) return;
                        aiBody.Text = CompanionClient.FormatErrorMessage(ex);
                        aiBody.Foreground = ThemeHelper.Brush(p.Danger);
                    }
                }
                aiTriggerBtn.Click += async (_, _) => await RunAiAsync();

                var aiRow = new StackPanel { Spacing = 6, Padding = new Thickness(4, 10, 4, 10) };
                var aiHead = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 7 };
                aiHead.Children.Add(CreateProviderOrb(null, dark, size: 20, companionAi: true));
                aiHead.Children.Add(new TextBlock { Text = L10n.T("书伴 AI 精翻"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = ThemeHelper.Brush(p.T1), VerticalAlignment = VerticalAlignment.Center });
                aiRow.Children.Add(aiHead);
                if (string.Equals(aiMode, "auto", StringComparison.OrdinalIgnoreCase))
                {
                    aiRow.Children.Add(aiBody);
                    _ = RunAiAsync();
                }
                else
                {
                    aiBody.Visibility = Visibility.Collapsed;
                    aiRow.Children.Add(aiTriggerBtn);
                    aiRow.Children.Add(aiBody);
                }
                resultsStack.Children.Add(aiRow);
            }
        }

        var reRunBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Content = YYIcons.Make("sync-arrows", 13, ThemeHelper.Brush(p.T2)),
        };
        ToolTipService.SetToolTip(reRunBtn, L10n.T("重新翻译"));
        reRunBtn.Click += async (_, _) => await RunAllAsync();
        targetCombo.SelectionChanged += async (_, _) => await RunAllAsync();

        var topBar = new Grid { ColumnSpacing = 8 };
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topBar.Children.Add(new TextBlock { Text = L10n.T("自动检测 →"), FontSize = 12, Foreground = ThemeHelper.Brush(p.T2), VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(targetCombo, 1);
        topBar.Children.Add(targetCombo);
        Grid.SetColumn(reRunBtn, 2);
        topBar.Children.Add(reRunBtn);

        // Pure-icon footer actions (Direction ①)
        var copyPrimaryBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Content = YYIcons.Make("share", 13, ThemeHelper.Brush(p.T1)),
        };
        ToolTipService.SetToolTip(copyPrimaryBtn, L10n.T("复制主译文"));
        copyPrimaryBtn.Click += (_, _) =>
        {
            if (!string.IsNullOrEmpty(primaryTranslation))
                CopyText(primaryTranslation, L10n.T("已复制主译文"));
        };

        var vocabBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Content = YYIcons.Make("vocab", 13, ThemeHelper.Brush(p.T1)),
        };
        ToolTipService.SetToolTip(vocabBtn, L10n.T("加入生词本"));
        vocabBtn.Click += (_, _) =>
        {
            string word = sourceBox.Text.Trim();
            if (string.IsNullOrEmpty(word)) return;
            try
            {
                library.AddWord(word, null, primaryTranslation ?? "", bookId, currentSection, 0, word);
                showFeedback?.Invoke(L10n.T("加入了生词本"));
            }
            catch { }
        };

        var settingsBtn = new Button
        {
            Style = (Style)Application.Current.Resources["YYToolbarIconButtonStyle"],
            Content = YYIcons.Make("sliders", 13, ThemeHelper.Brush(p.T2)),
        };
        ToolTipService.SetToolTip(settingsBtn, L10n.T("翻译引擎设置"));

        var footer = new Grid();
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.Children.Add(copyPrimaryBtn);
        Grid.SetColumn(vocabBtn, 1);
        footer.Children.Add(vocabBtn);
        Grid.SetColumn(settingsBtn, 3);
        footer.Children.Add(settingsBtn);

        var body = new StackPanel { Spacing = 10, Width = 430 };
        body.Children.Add(topBar);
        body.Children.Add(sourceBox);
        body.Children.Add(new ScrollViewer { MaxHeight = 330, Content = resultsStack });
        body.Children.Add(new Border { Height = 1, Background = ThemeHelper.Brush(p.Line) });
        body.Children.Add(footer);

        var dlg = new ContentDialog
        {
            XamlRoot = xamlRoot,
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
            CloseButtonText = L10n.T("关闭"),
            Content = body,
        };
        settingsBtn.Click += (_, _) =>
        {
            dlg.Hide();
            openSettings?.Invoke();
        };
        dlg.Opened += async (_, _) => await RunAllAsync();
        dlg.Closed += (_, _) => { try { runCts?.Cancel(); runCts?.Dispose(); } catch { } };
        await dlg.ShowAsync();
    }

    public static async Task<bool> ShowProviderEditorDialogAsync(
        XamlRoot xamlRoot,
        LibraryService library,
        TranslateProviderConfig? existing,
        bool dark)
    {
        var p = ThemeHelper.Palette(dark);
        var chromeBg = ThemeHelper.Brush(dark ? Color.FromArgb(255, 22, 23, 25) : Color.FromArgb(255, 251, 250, 250));
        var cardBrush = ThemeHelper.Brush(p.Card);
        var insetBrush = ThemeHelper.Brush(p.Inset);
        var lineBrush = ThemeHelper.Brush(p.Line);
        var t1Brush = ThemeHelper.Brush(p.T1);
        var t2Brush = ThemeHelper.Brush(p.T2);
        var t3Brush = ThemeHelper.Brush(p.T3);
        var okBrush = ThemeHelper.Brush(p.Ok);
        var dangerBrush = ThemeHelper.Brush(p.Danger);

        bool changed = false;
        var host = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch, Width = 446 };

        var dlg = new ContentDialog
        {
            XamlRoot = xamlRoot,
            RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light,
            Background = chromeBg,
            BorderBrush = lineBrush,
            CornerRadius = new CornerRadius(14),
            CloseButtonText = L10n.T("关闭"),
            Content = host,
        };

        static string KindTitle(TranslateProviderKind k) => k switch
        {
            TranslateProviderKind.MicrosoftEdge => L10n.T("微软翻译"),
            TranslateProviderKind.GoogleFree => L10n.T("Google 镜像"),
            TranslateProviderKind.Lingva => "Lingva",
            TranslateProviderKind.TencentTmt => L10n.T("腾讯云翻译"),
            TranslateProviderKind.DeepLFree => "DeepL",
            _ => L10n.T("自定义添加"),
        };

        static string KindTag(TranslateProviderKind k) => k switch
        {
            TranslateProviderKind.MicrosoftEdge => L10n.T("直连 · 支持批量"),
            TranslateProviderKind.GoogleFree => L10n.T("可填反代地址"),
            TranslateProviderKind.Lingva => L10n.T("开源免 Key 代理"),
            TranslateProviderKind.TencentTmt => L10n.T("500 万字 / 月"),
            TranslateProviderKind.DeepLFree => L10n.T("50 万字 / 月"),
            _ => "HTTP / JSON",
        };

        static string KindHint(TranslateProviderKind k) => k switch
        {
            TranslateProviderKind.MicrosoftEdge => L10n.T("开箱免配置使用，仅在网络受限时填写自建镜像地址。"),
            TranslateProviderKind.GoogleFree => L10n.T("默认直连 Google 翻译，也可填入自建反代镜像地址。"),
            TranslateProviderKind.Lingva => L10n.T("开源 Google 翻译前端代理，可替换为你自己的实例地址。"),
            TranslateProviderKind.TencentTmt => L10n.T("SecretId 与 SecretKey 仅保存在当前设备，不同步、不上传。"),
            TranslateProviderKind.DeepLFree => L10n.T("以 :fx 结尾的密钥会自动走 DeepL Free 接口；密钥仅存本机。"),
            _ => L10n.T("支持 Via 风格变量 {{text}}、{{from}}、{{to_upper}}、{{key}}，兼容 DeepLX 与 LibreTranslate。"),
        };

        Button MakeCardAction(string text, SolidColorBrush foreground)
        {
            return new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(12, 9, 12, 9),
                CornerRadius = new CornerRadius(10),
                Background = cardBrush,
                BorderBrush = lineBrush,
                BorderThickness = new Thickness(0.5),
                Foreground = foreground,
                Content = new TextBlock { Text = text, FontSize = 12.5, Foreground = foreground },
            };
        }

        UIElement BuildForm(TranslateProviderKind k, bool isAdd)
        {
            dlg.Title = isAdd ? KindTitle(k) : existing!.Name;
            var credsInit = existing is not null ? library.GetTranslateCredentials(existing.Id) : new TranslateCredentials("", "", "");
            string defName = k == TranslateProviderKind.CustomHttp ? "DeepLX" : KindTitle(k);
            string defEndpoint = k switch
            {
                TranslateProviderKind.TencentTmt => "ap-guangzhou",
                TranslateProviderKind.Lingva => "https://lingva.ml",
                _ => "",
            };
            var nameBox = new TextBox { Header = L10n.T("名称"), Text = isAdd ? defName : existing!.Name };
            string endpointLabel = k switch
            {
                TranslateProviderKind.TencentTmt => L10n.T("地域"),
                TranslateProviderKind.DeepLFree => L10n.T("代理地址（选填）"),
                TranslateProviderKind.Lingva => L10n.T("实例地址"),
                TranslateProviderKind.CustomHttp => L10n.T("接口地址"),
                _ => L10n.T("镜像地址（选填）"),
            };
            var endpointBox = new TextBox { Header = endpointLabel, Text = isAdd ? defEndpoint : existing!.Endpoint };
            var keyBox = new PasswordBox
            {
                Header = k == TranslateProviderKind.TencentTmt ? "SecretId" : (k == TranslateProviderKind.DeepLFree ? "API Key" : "Key（{{key}}）"),
                Password = isAdd ? "" : credsInit.ApiKey,
            };
            var secretBox = new PasswordBox { Header = "SecretKey", Password = isAdd ? "" : credsInit.ApiSecret };
            string method = !isAdd && string.Equals(existing!.HttpMethod, "GET", StringComparison.OrdinalIgnoreCase) ? "GET" : "POST";
            var headersBox = new TextBox
            {
                Header = L10n.T("请求头（选填 JSON）"),
                Text = isAdd ? (k == TranslateProviderKind.CustomHttp ? "{\"Authorization\":\"Bearer {{key}}\"}" : "") : existing!.HeadersJson,
            };
            var bodyBox = new TextBox
            {
                Header = L10n.T("请求体模板（{{text}} {{from}} {{to_upper}}）"),
                Text = isAdd ? "{\"text\":\"{{text}}\",\"source_lang\":\"{{from_upper}}\",\"target_lang\":\"{{to_upper}}\"}" : existing!.BodyTemplate,
                AcceptsReturn = true,
                TextWrapping = TextWrapping.Wrap,
            };
            var jsonPathBox = new TextBox
            {
                Header = L10n.T("译文路径"),
                Text = isAdd ? "$.data" : existing!.ResultJsonPath,
            };
            var errText = new TextBlock { FontSize = 11.5, Foreground = dangerBrush, Visibility = Visibility.Collapsed, TextWrapping = TextWrapping.Wrap };
            var statusText = new TextBlock { FontSize = 11.5, Foreground = okBrush, Visibility = Visibility.Collapsed, TextWrapping = TextWrapping.Wrap };

            var cardInner = new StackPanel { Spacing = 9 };
            cardInner.Children.Add(nameBox);

            if (k == TranslateProviderKind.TencentTmt)
            {
                cardInner.Children.Add(keyBox);
                cardInner.Children.Add(secretBox);
                cardInner.Children.Add(endpointBox);
            }
            else if (k == TranslateProviderKind.DeepLFree)
            {
                cardInner.Children.Add(keyBox);
                cardInner.Children.Add(endpointBox);
            }
            else if (k == TranslateProviderKind.CustomHttp)
            {
                var tplRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                var deeplxChip = new Button
                {
                    Padding = new Thickness(7, 2, 7, 2),
                    MinHeight = 0,
                    CornerRadius = new CornerRadius(5),
                    BorderThickness = new Thickness(0),
                    Background = insetBrush,
                    Content = new TextBlock { Text = "DeepLX", FontSize = 11, Foreground = t2Brush },
                };
                deeplxChip.Click += (_, _) =>
                {
                    nameBox.Text = "DeepLX";
                    endpointBox.Text = "https://your-host/translate";
                    headersBox.Text = "{\"Authorization\":\"Bearer {{key}}\"}";
                    bodyBox.Text = "{\"text\":\"{{text}}\",\"source_lang\":\"{{from_upper}}\",\"target_lang\":\"{{to_upper}}\"}";
                    jsonPathBox.Text = "$.data";
                };
                var libreChip = new Button
                {
                    Padding = new Thickness(7, 2, 7, 2),
                    MinHeight = 0,
                    CornerRadius = new CornerRadius(5),
                    BorderThickness = new Thickness(0),
                    Background = insetBrush,
                    Content = new TextBlock { Text = "LibreTranslate", FontSize = 11, Foreground = t2Brush },
                };
                libreChip.Click += (_, _) =>
                {
                    nameBox.Text = "LibreTranslate";
                    endpointBox.Text = "https://libretranslate.com/translate";
                    headersBox.Text = "";
                    bodyBox.Text = "{\"q\":\"{{text}}\",\"source\":\"{{from_short}}\",\"target\":\"{{to_short}}\",\"api_key\":\"{{key}}\"}";
                    jsonPathBox.Text = "$.translatedText";
                };
                tplRow.Children.Add(deeplxChip);
                tplRow.Children.Add(libreChip);
                cardInner.Children.Add(tplRow);
                cardInner.Children.Add(endpointBox);

                var methodSeg = YYChrome.MakeSegmentedBar(
                    [("POST", "POST"), ("GET", "GET")],
                    method,
                    val =>
                    {
                        method = val;
                        bodyBox.Visibility = method == "POST" ? Visibility.Visible : Visibility.Collapsed;
                    },
                    dark,
                    fontSize: 11.5,
                    height: 28);
                bodyBox.Visibility = method == "POST" ? Visibility.Visible : Visibility.Collapsed;
                var mRow = new Grid();
                mRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                mRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                mRow.Children.Add(new TextBlock { Text = L10n.T("方式"), FontSize = 12.5, Foreground = t1Brush, VerticalAlignment = VerticalAlignment.Center });
                Grid.SetColumn(methodSeg, 1);
                mRow.Children.Add(methodSeg);
                cardInner.Children.Add(mRow);
                cardInner.Children.Add(keyBox);
                cardInner.Children.Add(headersBox);
                cardInner.Children.Add(bodyBox);
                cardInner.Children.Add(jsonPathBox);
            }
            else
            {
                cardInner.Children.Add(endpointBox);
            }

            TranslateProviderConfig BuildDraft() => new(
                existing?.Id ?? "",
                nameBox.Text.Trim(),
                k,
                existing?.Enabled ?? true,
                endpointBox.Text,
                k == TranslateProviderKind.CustomHttp ? method : "",
                k == TranslateProviderKind.CustomHttp ? headersBox.Text : "",
                k == TranslateProviderKind.CustomHttp ? bodyBox.Text : "",
                k == TranslateProviderKind.CustomHttp ? jsonPathBox.Text : "");

            bool SaveNow()
            {
                try
                {
                    var saved = library.SaveTranslateProvider(BuildDraft());
                    library.Prefs.TranslateApiKeys[saved.Id] = keyBox.Password.Trim();
                    library.Prefs.TranslateApiSecrets[saved.Id] = secretBox.Password.Trim();
                    library.SavePrefs();
                    changed = true;
                    return true;
                }
                catch (Exception ex)
                {
                    errText.Text = ex.Message;
                    errText.Visibility = Visibility.Visible;
                    return false;
                }
            }

            var panel = new StackPanel { Spacing = 10 };
            if (isAdd)
            {
                var backBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = $"‹ {L10n.T("返回服务列表")}",
                    Padding = new Thickness(0, 2, 6, 2),
                };
                backBtn.Click += (_, _) => ShowPicker();
                panel.Children.Add(backBtn);
            }
            panel.Children.Add(new Border
            {
                Background = cardBrush,
                BorderBrush = lineBrush,
                BorderThickness = new Thickness(0.5),
                CornerRadius = new CornerRadius(11),
                Padding = new Thickness(12),
                Child = cardInner,
            });
            panel.Children.Add(new TextBlock { Text = KindHint(k), FontSize = 11, Foreground = t3Brush, TextWrapping = TextWrapping.Wrap });

            if (isAdd)
            {
                var checkAddBtn = MakeCardAction(L10n.T("检查并添加"), okBrush);
                var skipBtn = new Button
                {
                    Style = (Style)Application.Current.Resources["YYTextActionButtonStyle"],
                    Content = L10n.T("跳过检查，直接添加"),
                    Foreground = t2Brush,
                    Padding = new Thickness(2, 2, 6, 2),
                };
                void SyncAddState()
                {
                    bool hasName = !string.IsNullOrWhiteSpace(nameBox.Text);
                    bool needsKey = k is TranslateProviderKind.TencentTmt or TranslateProviderKind.DeepLFree;
                    bool filled = hasName
                        && (!needsKey || !string.IsNullOrWhiteSpace(keyBox.Password))
                        && (k != TranslateProviderKind.TencentTmt || !string.IsNullOrWhiteSpace(secretBox.Password))
                        && (k != TranslateProviderKind.CustomHttp || !string.IsNullOrWhiteSpace(endpointBox.Text));
                    checkAddBtn.IsEnabled = filled;
                    skipBtn.Visibility = hasName ? Visibility.Visible : Visibility.Collapsed;
                }
                nameBox.TextChanged += (_, _) => SyncAddState();
                endpointBox.TextChanged += (_, _) => SyncAddState();
                keyBox.PasswordChanged += (_, _) => SyncAddState();
                secretBox.PasswordChanged += (_, _) => SyncAddState();
                SyncAddState();

                checkAddBtn.Click += async (_, _) =>
                {
                    checkAddBtn.IsEnabled = false;
                    skipBtn.IsEnabled = false;
                    errText.Visibility = Visibility.Collapsed;
                    checkAddBtn.Content = new TextBlock { Text = L10n.T("正在检查连接…"), FontSize = 12.5, Foreground = okBrush };
                    var creds = new TranslateCredentials(keyBox.Password.Trim(), secretBox.Password.Trim(), "");
                    var res = await MultiTranslateClient.Shared.ExecuteAsync(BuildDraft(), creds, ["Hello world"], "en", "zh-Hans");
                    checkAddBtn.Content = new TextBlock { Text = L10n.T("检查并添加"), FontSize = 12.5, Foreground = okBrush };
                    skipBtn.IsEnabled = true;
                    SyncAddState();
                    if (res.Ok && res.Translations.Length > 0)
                    {
                        if (SaveNow()) dlg.Hide();
                    }
                    else
                    {
                        errText.Text = res.ErrorMessage ?? L10n.T("连接失败");
                        errText.Visibility = Visibility.Visible;
                    }
                };
                skipBtn.Click += (_, _) =>
                {
                    if (SaveNow()) dlg.Hide();
                };
                panel.Children.Add(checkAddBtn);
                panel.Children.Add(errText);
                panel.Children.Add(skipBtn);
            }
            else
            {
                var checkBtn = MakeCardAction(L10n.T("检查连接"), okBrush);
                checkBtn.Click += async (_, _) =>
                {
                    checkBtn.IsEnabled = false;
                    errText.Visibility = Visibility.Collapsed;
                    statusText.Visibility = Visibility.Collapsed;
                    var creds = new TranslateCredentials(keyBox.Password.Trim(), secretBox.Password.Trim(), "");
                    var res = await MultiTranslateClient.Shared.ExecuteAsync(BuildDraft(), creds, ["Hello world"], "en", "zh-Hans");
                    checkBtn.IsEnabled = true;
                    if (res.Ok && res.Translations.Length > 0)
                    {
                        statusText.Text = $"{L10n.T("正常")} · {res.LatencyMs} ms";
                        statusText.Visibility = Visibility.Visible;
                    }
                    else
                    {
                        errText.Text = res.ErrorMessage ?? L10n.T("连接失败");
                        errText.Visibility = Visibility.Visible;
                    }
                };
                var saveBtn = MakeCardAction(L10n.T("保存更改"), okBrush);
                saveBtn.Click += (_, _) =>
                {
                    if (SaveNow()) dlg.Hide();
                };
                var removeBtn = MakeCardAction($"{L10n.T("移除")} {existing!.Name}", dangerBrush);
                removeBtn.Click += (_, _) =>
                {
                    library.RemoveTranslateProvider(existing.Id);
                    changed = true;
                    dlg.Hide();
                };
                panel.Children.Add(checkBtn);
                panel.Children.Add(statusText);
                panel.Children.Add(errText);
                panel.Children.Add(saveBtn);
                panel.Children.Add(removeBtn);
            }
            return new ScrollViewer { MaxHeight = 460, Content = panel };
        }

        void ShowPicker()
        {
            dlg.Title = L10n.T("添加翻译引擎");
            var groupsPanel = new StackPanel { Spacing = 12 };
            var groups = new (string Title, TranslateProviderKind[] Kinds)[]
            {
                (L10n.T("免配置免费"), [TranslateProviderKind.MicrosoftEdge, TranslateProviderKind.GoogleFree, TranslateProviderKind.Lingva]),
                (L10n.T("官方免费额度"), [TranslateProviderKind.TencentTmt, TranslateProviderKind.DeepLFree]),
            };
            foreach (var (gTitle, gKinds) in groups)
            {
                groupsPanel.Children.Add(new TextBlock
                {
                    Text = gTitle,
                    FontSize = 11,
                    FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                    Foreground = t3Brush,
                    Margin = new Thickness(4, 0, 0, -6),
                });
                var grid = new Grid { ColumnSpacing = 7, RowSpacing = 7 };
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                int rows = (gKinds.Length + 1) / 2;
                for (int r = 0; r < rows; r++)
                    grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                for (int i = 0; i < gKinds.Length; i++)
                {
                    var kCap = gKinds[i];
                    var inner = new Grid { ColumnSpacing = 8 };
                    inner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    inner.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    inner.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    inner.Children.Add(CreateProviderOrb(kCap, dark, size: 22));
                    var textCol = new StackPanel { Spacing = 1, VerticalAlignment = VerticalAlignment.Center };
                    textCol.Children.Add(new TextBlock { Text = KindTitle(kCap), FontSize = 12, Foreground = t1Brush, TextTrimming = TextTrimming.CharacterEllipsis });
                    textCol.Children.Add(new TextBlock { Text = KindTag(kCap), FontSize = 10, Foreground = t3Brush, TextTrimming = TextTrimming.CharacterEllipsis });
                    Grid.SetColumn(textCol, 1);
                    inner.Children.Add(textCol);
                    var chev = new TextBlock { Text = "›", FontSize = 13, Foreground = t3Brush, VerticalAlignment = VerticalAlignment.Center };
                    Grid.SetColumn(chev, 2);
                    inner.Children.Add(chev);
                    var tile = new Button
                    {
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Stretch,
                        Padding = new Thickness(10, 9, 10, 9),
                        CornerRadius = new CornerRadius(10),
                        Background = cardBrush,
                        BorderBrush = lineBrush,
                        BorderThickness = new Thickness(0.5),
                        Content = inner,
                    };
                    tile.Click += (_, _) => host.Content = BuildForm(kCap, isAdd: true);
                    Grid.SetRow(tile, i / 2);
                    Grid.SetColumn(tile, i % 2);
                    grid.Children.Add(tile);
                }
                groupsPanel.Children.Add(grid);
            }

            var footerInner = new StackPanel { Spacing = 1 };
            footerInner.Children.Add(new TextBlock { Text = $"+  {L10n.T("自定义添加")}", FontSize = 12, Foreground = t1Brush });
            footerInner.Children.Add(new TextBlock { Text = L10n.T("任何返回 JSON 的 HTTP 接口（DeepLX、LibreTranslate）"), FontSize = 10.5, Foreground = t3Brush });
            var customFooter = new Button
            {
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(12, 9, 12, 9),
                CornerRadius = new CornerRadius(11),
                Background = cardBrush,
                BorderBrush = lineBrush,
                BorderThickness = new Thickness(0.5),
                Content = footerInner,
            };
            customFooter.Click += (_, _) => host.Content = BuildForm(TranslateProviderKind.CustomHttp, isAdd: true);

            var root = new StackPanel { Spacing = 12 };
            root.Children.Add(groupsPanel);
            root.Children.Add(customFooter);
            host.Content = root;
        }

        if (existing is null)
            ShowPicker();
        else
            host.Content = BuildForm(existing.Kind, isAdd: false);

        await dlg.ShowAsync();
        return changed;
    }
}
